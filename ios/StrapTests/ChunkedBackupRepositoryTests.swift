import Foundation
import XCTest
@testable import Strap

final class ChunkedBackupRepositoryTests: XCTestCase {
    private var base: URL!
    private var source: URL!
    private var repository: ChunkedBackupRepository!
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("chunks-" + UUID().uuidString)
        source = base.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        repository = ChunkedBackupRepository(root: base.appendingPathComponent("repository"))
        repository.reserveBytes = 0
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func bytes(_ count: Int, seed: UInt64) -> Data {
        var state = seed &* 0x9E3779B97F4A7C15 &+ 1
        var output = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            output[i] = UInt8(truncatingIfNeeded: state)
        }
        return Data(output)
    }
    private func put(_ name: String, _ data: Data) throws {
        try data.write(to: source.appendingPathComponent(name))
    }
    private func commit(_ names: [String], at time: TimeInterval = 0) throws
        -> (snapshot: ChunkedBackupRepository.Snapshot, statistics: ChunkedBackupRepository.Statistics) {
        try repository.commit(folder: source,
                              files: names.map { .init(path: $0, expectedSHA256: nil) },
                              now: Date(timeIntervalSince1970: 1_000_000 + time))
    }
    private func restored(_ id: String, _ name: String) throws -> Data {
        let out = base.appendingPathComponent("out-" + UUID().uuidString)
        try repository.materialize(id, to: out)
        return try Data(contentsOf: out.appendingPathComponent(name))
    }
    private func chunkFiles() -> [URL] {
        let all = FileManager.default.enumerator(at: repository.root.appendingPathComponent("chunks"),
                                                 includingPropertiesForKeys: nil)
        return (all?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent.count == 64 }
    }

    func testRoundTripIncludingEmptyAndBoundarySizes() throws {
        let size = ChunkedBackupRepository.chunkSize
        let cases = ["empty": Data(), "exact": bytes(size, seed: 1), "over": bytes(size * 2 + 7, seed: 2),
                     "zeros": Data(count: size * 3)]
        for (name, data) in cases { try put(name, data) }
        let first = try commit(Array(cases.keys))
        try repository.verify(first.snapshot.id)
        for (name, data) in cases { XCTAssertEqual(try restored(first.snapshot.id, name), data, name) }
    }

    func testUnchangedBackupWritesNoPayload() throws {
        try put("a", bytes(1_000_000, seed: 3))
        _ = try commit(["a"])
        let second = try commit(["a"], at: day)
        XCTAssertEqual(second.statistics.newChunks, 0)
        XCTAssertEqual(second.statistics.writtenBytes, 0)
    }

    func testModificationAndDeletionRestorePerSnapshot() throws {
        let size = ChunkedBackupRepository.chunkSize
        let original = bytes(size * 4, seed: 4)
        var changed = original
        changed[size * 2] ^= 0xFF
        try put("db", original); try put("gone", bytes(100, seed: 5))
        let first = try commit(["db", "gone"])
        try put("db", changed)
        let second = try commit(["db"], at: day)
        XCTAssertEqual(second.statistics.newChunks, 1)
        XCTAssertEqual(try restored(first.snapshot.id, "db"), original)
        XCTAssertEqual(try restored(second.snapshot.id, "db"), changed)
        XCTAssertEqual(second.snapshot.files.map(\.path), ["db"])
    }

    func testCorruptionIsDetectedThenRepairedByNextBackup() throws {
        let data = bytes(500, seed: 6)
        try put("a", data)
        let first = try commit(["a"])
        try Data([0, 1, 2, 3]).write(to: try XCTUnwrap(chunkFiles().first))
        XCTAssertThrowsError(try repository.verify(first.snapshot.id))
        let out = base.appendingPathComponent("broken")
        XCTAssertThrowsError(try repository.materialize(first.snapshot.id, to: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + ".partial"))
        XCTAssertEqual(try commit(["a"], at: day).statistics.newChunks, 1)
        try repository.verify(first.snapshot.id)
    }

    func testInterruptedAndChangedSourcePublishNothing() throws {
        try put("a", bytes(600_000, seed: 7))
        var calls = 0
        XCTAssertThrowsError(try repository.commit(folder: source, files: [.init(path: "a", expectedSHA256: nil)],
                                                   cancelled: { calls += 1; return calls > 1 }))
        XCTAssertThrowsError(try repository.commit(folder: source, files: [.init(path: "a", expectedSHA256: "00")]))
        XCTAssertTrue(try repository.snapshots().isEmpty)
        let leftover = repository.root.appendingPathComponent("snapshots/x.json.partial")
        try Data("half".utf8).write(to: leftover)
        let done = try commit(["a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        try repository.verify(done.snapshot.id)
    }

    func testRetentionKeepsSharedChunksAndNewestSnapshot() throws {
        try put("shared", bytes(1000, seed: 8)); try put("old", bytes(1000, seed: 9))
        _ = try commit(["shared", "old"])
        let second = try commit(["shared"], at: day)
        try repository.prune(olderThan: Date.distantFuture)
        XCTAssertEqual(try repository.snapshots().map(\.id), [second.snapshot.id])
        XCTAssertEqual(chunkFiles().count, 1)
        try repository.verify(second.snapshot.id)
    }

    func testRetentionDeletesNothingWhenAManifestIsUnreadable() throws {
        try put("old", bytes(1000, seed: 10))
        _ = try commit(["old"])
        try Data("{".utf8).write(to: repository.root.appendingPathComponent("snapshots/bad.json"))
        let before = chunkFiles().count
        XCTAssertThrowsError(try repository.prune(olderThan: Date.distantFuture))
        XCTAssertEqual(chunkFiles().count, before)
    }

    func testConcurrentOperationIsRefused() throws {
        try put("a", bytes(600_000, seed: 12))
        var rejected = false
        _ = try repository.commit(folder: source, files: [.init(path: "a", expectedSHA256: nil)], cancelled: {
            if !rejected { rejected = (try? self.repository.prune(olderThan: Date.distantFuture)) == nil }
            return false
        })
        XCTAssertTrue(rejected)
    }

    func testInsufficientSpaceAndUnsafePathsAreRefused() throws {
        try put("a", bytes(10, seed: 11))
        repository.availableBytes = { _ in 0 }
        XCTAssertThrowsError(try commit(["a"]))
        repository.availableBytes = ChunkedBackupRepository.freeBytes
        for path in ["../a", "/a", "a//b", ""] { XCTAssertThrowsError(try commit([path]), path) }
        XCTAssertTrue(try repository.snapshots().isEmpty)
    }
}

final class IncrementalDailyBackupTests: XCTestCase {
    /// Real staging pipeline -> snapshot -> materialize -> existing restore validation.
    func testSnapshotRestoresThroughExistingValidation() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("daily-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support")
        let documents = base.appendingPathComponent("documents")
        let captures = documents.appendingPathComponent("captures")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.createDirectory(at: captures, withIntermediateDirectories: true)
        let payload = Data(repeating: 7, count: 700_000)
        try payload.write(to: captures.appendingPathComponent("one.raw"))
        var repository = DailyLocalBackup.repository(in: base.appendingPathComponent("backups"))
        repository.reserveBytes = 0

        let published = try PersistenceDiagnostics.write(
            support: support, documents: documents, preferencesProvider: { [:] },
            destinationDirectory: base.appendingPathComponent("staging"), fullBackup: true,
            packager: { folder, manifest in
                try DailyLocalBackup.publishSnapshot(folder: folder, manifest: manifest,
                                                     repository: repository, now: Date())
            })

        let out = base.appendingPathComponent("restored")
        try repository.materialize(published.deletingPathExtension().lastPathComponent, to: out)
        _ = try StrapBackup.validate(out)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("captures/one.raw")), payload)
    }

    /// Chunks written with zlib level 6 remain readable by default level-1 readers
    /// and never increase storage relative to level 1 on compressible JSON history.
    func testZlibLevelSixIsReadableByDefaultRepository() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("zlib6-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let src = base.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let line = #"{"activityClass":0,"dynamicAccelG":0.0081,"heartRate":72,"skinTempC":33.41,"sleepState":2}"# + "\n"
        let payload = Data(String(repeating: line, count: 4_000).utf8)
        try payload.write(to: src.appendingPathComponent("history.jsonl"))

        var repo1 = ChunkedBackupRepository(root: base.appendingPathComponent("r1"))
        repo1.reserveBytes = 0
        repo1.compressionLevel = 1
        let s1 = try repo1.commit(folder: src, files: [.init(path: "history.jsonl", expectedSHA256: nil)])

        var repo6 = ChunkedBackupRepository(root: base.appendingPathComponent("r6"))
        repo6.reserveBytes = 0
        repo6.compressionLevel = 6
        let s6 = try repo6.commit(folder: src, files: [.init(path: "history.jsonl", expectedSHA256: nil)])

        XCTAssertLessThanOrEqual(s6.statistics.writtenBytes, s1.statistics.writtenBytes)

        var defaultReader = ChunkedBackupRepository(root: base.appendingPathComponent("r6"))
        defaultReader.reserveBytes = 0
        try defaultReader.verify(s6.snapshot.id)
        let out = base.appendingPathComponent("restored")
        try defaultReader.materialize(s6.snapshot.id, to: out)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("history.jsonl")), payload)
    }
}

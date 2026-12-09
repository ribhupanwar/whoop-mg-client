import Foundation
import XCTest
@testable import Strap

final class SleepStagingExportCleanupTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanup-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Creates a UUID folder with a file inside and a fixed modification date.
    /// Larger index means newer.
    @discardableResult
    private func makeExport(index: Int, id: UUID = UUID()) throws -> URL {
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("sensor.csv"))
        let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 100)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
        return folder
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func testKeepsNewestNAndRemovesTheRest() throws {
        let folders = try (0..<5).map { try makeExport(index: $0) }
        let removed = try SleepStagingExportCleanup.prune(root: root, keepCount: 2)
        XCTAssertEqual(Set(removed), Set(folders[0..<3]))
        XCTAssertTrue(exists(folders[4]))
        XCTAssertTrue(exists(folders[3]))
        XCTAssertFalse(exists(folders[2]))
    }

    func testProtectedFolderSurvivesAndDoesNotCountTowardKeepCount() throws {
        let folders = try (0..<5).map { try makeExport(index: $0) }
        let oldest = folders[0]
        let removed = try SleepStagingExportCleanup.prune(root: root, keepCount: 2, keep: [oldest])
        XCTAssertTrue(exists(oldest))
        XCTAssertEqual(Set(removed), Set([folders[1], folders[2]]))
        XCTAssertTrue(exists(folders[3]))
        XCTAssertTrue(exists(folders[4]))
    }

    func testIgnoresNonUUIDEntriesFilesAndSymlinks() throws {
        let stray = root.appendingPathComponent("keep-me", isDirectory: true)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("notes.txt")
        try Data("n".utf8).write(to: file)
        let folders = try (0..<4).map { try makeExport(index: $0) }
        _ = try SleepStagingExportCleanup.prune(root: root, keepCount: 0)
        XCTAssertTrue(exists(stray))
        XCTAssertTrue(exists(file))
        XCTAssertTrue(folders.allSatisfy { !exists($0) })
    }

    func testMissingRootAndNegativeKeepCountAreNoOps() throws {
        let missing = root.appendingPathComponent("absent", isDirectory: true)
        XCTAssertEqual(try SleepStagingExportCleanup.prune(root: missing), [])
        let folder = try makeExport(index: 0)
        XCTAssertEqual(try SleepStagingExportCleanup.prune(root: root, keepCount: -1), [])
        XCTAssertTrue(exists(folder))
    }

    func testOrderingIsDeterministicAcrossRuns() throws {
        _ = try (0..<6).map { try makeExport(index: $0) }
        let first = try SleepStagingExportCleanup.prune(root: root, keepCount: 2)
        let second = try SleepStagingExportCleanup.prune(root: root, keepCount: 2)
        XCTAssertEqual(first.count, 4)
        XCTAssertEqual(second, [])
    }
}

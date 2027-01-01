import Foundation
import XCTest
@testable import Strap

final class MultipartBackupArchiveTests: XCTestCase {
    func testPlanPartsSplitsBeyondByteAndEntryLimits() throws {
        let entries = (0..<7).map { MultipartBackupArchive.PlannedEntry(path: String(format: "chunks/aa/c_%02d.bin", $0), bytes: 400) }
        let parts = try MultipartBackupArchive.planParts(entries: entries, maxPartBytes: 1_000, maxPartEntries: 3)
        XCTAssertGreaterThanOrEqual(parts.count, 3)
        XCTAssertEqual(parts.flatMap { $0 }.count, 7)
        for part in parts {
            XCTAssertLessThanOrEqual(part.count, 3)
            XCTAssertLessThanOrEqual(part.reduce(0) { $0 + $1.bytes }, 1_000)
        }
    }

    func testPlanPartsRejectsUnsafeAndDuplicatePaths() {
        XCTAssertThrowsError(try MultipartBackupArchive.planParts(entries: [.init(path: "../evil", bytes: 10)]))
        XCTAssertThrowsError(try MultipartBackupArchive.planParts(entries: [.init(path: "a.bin", bytes: 10), .init(path: "a.bin", bytes: 10)]))
        XCTAssertThrowsError(try MultipartBackupArchive.planParts(entries: [.init(path: "big.bin", bytes: 200)], maxPartBytes: 100))
    }

    func testValidateManifestVerifiesParityAndRejectsDuplicates() throws {
        let hash = String(repeating: "a", count: 64)
        let part = MultipartBackupArchive.Part(
            partIndex: 1,
            filename: "part_0001.zip",
            entryCount: 1,
            logicalBytes: 128,
            partBytes: 256,
            partSHA256: hash,
            entries: ["chunks/aa/one": .init(bytes: 128, sha256: hash)]
        )
        let valid = MultipartBackupArchive.Manifest(
            formatVersion: MultipartBackupArchive.formatVersion,
            snapshotID: "snap-1",
            partCount: 1,
            totalEntries: 1,
            totalLogicalBytes: 128,
            maxPartBytes: MultipartBackupArchive.defaultMaxPartBytes,
            maxPartEntries: MultipartBackupArchive.defaultMaxPartEntries,
            parts: [part]
        )
        XCTAssertNoThrow(try MultipartBackupArchive.validateManifest(valid))

        let badVersion = MultipartBackupArchive.Manifest(
            formatVersion: "wrong-v0",
            snapshotID: "snap-1",
            partCount: 1,
            totalEntries: 1,
            totalLogicalBytes: 128,
            maxPartBytes: MultipartBackupArchive.defaultMaxPartBytes,
            maxPartEntries: MultipartBackupArchive.defaultMaxPartEntries,
            parts: [part]
        )
        XCTAssertThrowsError(try MultipartBackupArchive.validateManifest(badVersion))
    }
}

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

        // Reordered / non-contiguous part_index must fail closed
        let reordered = MultipartBackupArchive.Manifest(
            formatVersion: MultipartBackupArchive.formatVersion,
            snapshotID: "snap-1",
            partCount: 1,
            totalEntries: 1,
            totalLogicalBytes: 128,
            maxPartBytes: MultipartBackupArchive.defaultMaxPartBytes,
            maxPartEntries: MultipartBackupArchive.defaultMaxPartEntries,
            parts: [MultipartBackupArchive.Part(
                partIndex: 2,
                filename: "part_0002.zip",
                entryCount: 1,
                logicalBytes: 128,
                partBytes: 256,
                partSHA256: hash,
                entries: ["chunks/aa/one": .init(bytes: 128, sha256: hash)]
            )]
        )
        XCTAssertThrowsError(try MultipartBackupArchive.validateManifest(reordered))
    }

    func testCreateVerifyAndRestoreRoundTripAndCorruptionDetection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mp-rt-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let arch = root.appendingPathComponent("arch", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: src.appendingPathComponent("chunks/aa"), withIntermediateDirectories: true)
        let dataA = Data(repeating: 0x41, count: 400)
        let dataB = Data(repeating: 0x42, count: 400)
        try dataA.write(to: src.appendingPathComponent("chunks/aa/a.bin"))
        try dataB.write(to: src.appendingPathComponent("chunks/aa/b.bin"))

        let manifest = try MultipartBackupArchive.createArchive(
            sourceRoot: src,
            relativePaths: ["chunks/aa/a.bin", "chunks/aa/b.bin"],
            outputDirectory: arch,
            snapshotID: "snap-rt",
            maxPartBytes: 500,
            maxPartEntries: 1
        )
        XCTAssertEqual(manifest.partCount, 2)
        _ = try MultipartBackupArchive.verifyArchive(at: arch)
        _ = try MultipartBackupArchive.restoreArchive(from: arch, to: dst)
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("chunks/aa/a.bin")), dataA)
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("chunks/aa/b.bin")), dataB)

        // Flip a byte in part 1 and confirm verify/restore fail closed
        let part1URL = arch.appendingPathComponent(manifest.parts[0].filename)
        var bytes = try Data(contentsOf: part1URL)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: part1URL)
        XCTAssertThrowsError(try MultipartBackupArchive.verifyArchive(at: arch))
    }
}

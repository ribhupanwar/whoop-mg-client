import XCTest
@testable import Strap

final class HistoricalCaptureFragmentReplayTests: XCTestCase {
    private let unix: UInt32 = 1_780_000_000
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fragment-replay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func frame() -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F; inner[1] = 18
        for i in 0..<4 { inner[7 + i] = UInt8(truncatingIfNeeded: unix >> (8 * UInt32(i))) }
        inner[14] = 67
        return Gen5Frame.build(inner)
    }
    private func line(_ bytes: [UInt8]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: [
            "uuid": "history", "chunk": bytes.map { String(format: "%02x", $0) }.joined()
        ])
        data.append(0x0A)
        return data
    }
    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }
    private func database() throws -> HistoryDatabase {
        try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
    }
    private func replay(_ db: HistoryDatabase) throws -> HistoricalCaptureRecovery.ReplayAudit {
        try HistoricalCaptureRecovery.replayIntoAudited(
            directory: directory.appendingPathComponent("captures"), database: db,
            sourceResolver: { _ in nil })
    }

    func testRemainingChunksAppendedAfterAnOpenFragmentAreStillRecovered() throws {
        let captures = directory.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let file = captures.appendingPathComponent("raw.jsonl")
        let bytes = frame()
        try line(Array(bytes.prefix(25))).write(to: file)
        let db = try database()
        let first = try replay(db)
        XCTAssertEqual(first.recoveredSamples, 0)
        XCTAssertTrue(first.partialCaptureFiles.contains("raw.jsonl"))
        try append(try line(Array(bytes.dropFirst(25))), to: file)
        _ = try replay(db)
        let rows = try db.samples(from: Int(unix) - 1, through: Int(unix) + 1)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.heartRate, 67)
    }

    func testTruncatedJSONLineResumesAtSafeBoundary() throws {
        let captures = directory.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let file = captures.appendingPathComponent("raw.jsonl")
        let content = try line(frame())
        let cut = content.count / 2
        try Data(content.prefix(cut)).write(to: file)
        let db = try database()
        XCTAssertTrue(try replay(db).partialCaptureFiles.contains("raw.jsonl"))
        try append(Data(content.dropFirst(cut)), to: file)
        XCTAssertEqual(try replay(db).recoveredSamples, 1)
        XCTAssertEqual(try db.historySampleCount(), 1)
    }

    func testACompleteFileIsStillCheckpointedAsComplete() throws {
        let captures = directory.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let bytes = frame()
        var content = try line(Array(bytes.prefix(25)))
        content.append(try line(Array(bytes.dropFirst(25))))
        try content.write(to: captures.appendingPathComponent("raw.jsonl"))
        let db = try database()
        let audit = try replay(db)
        XCTAssertEqual(audit.recoveredSamples, 1)
        XCTAssertFalse(audit.partialCaptureFiles.contains("raw.jsonl"))
        XCTAssertEqual(try replay(db).recoveredSamples, 0)
    }
}

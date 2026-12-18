import XCTest
@testable import Strap

final class RevisionEvidenceReplayTests: XCTestCase {
    private func record(_ revision: UInt8, index: UInt8 = 1, invalidSubsecond: Bool = false) -> [UInt8] {
        let size = revision == 26 ? 76 : (revision == 22 ? 176 : 24)
        var inner = [UInt8](repeating: 0, count: size)
        inner[0] = 0x2f; inner[1] = revision; inner[2] = 0x80
        inner[3] = index; inner[7] = 100
        if invalidSubsecond { inner[12] = 0x80 }
        if revision == 26 { inner[74] = 1 }
        if revision == 22 { inner[13] = 0xff } // opaque layout; not decoded
        return inner
    }

    private func append(_ row: [String: Any], to content: inout Data) throws {
        content.append(try JSONSerialization.data(withJSONObject: row))
        content.append(0x0a)
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func chunks(_ frame: [UInt8], into content: inout Data) throws {
        for part in [Array(frame.prefix(23)), Array(frame.dropFirst(23))] {
            try append(["uuid": RevisionEvidenceReplay.dataCharacteristic.uppercased(), "chunk": hex(part)], to: &content)
        }
    }

    func testCRCValidatedEvidenceIsSeparatedFromMirrorsAndPhysiologicalHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("capture.jsonl")
        let db = try HistoryDatabase(url: directory.appendingPathComponent("test.sqlite"))
        let valid = record(26)
        var content = Data()
        try chunks(Gen5Frame.build(valid), into: &content)
        try chunks(Gen5Frame.build(valid), into: &content) // duplicate
        try chunks(Gen5Frame.build(record(22)), into: &content)
        try chunks(Gen5Frame.build(record(24)), into: &content) // opaque supported envelope
        try chunks(Gen5Frame.build(record(23)), into: &content) // unknown revision, valid envelope
        try chunks(Gen5Frame.build(record(26, index: 2, invalidSubsecond: true)), into: &content)
        var corrupt = Gen5Frame.build(record(26, index: 3))
        corrupt[corrupt.count - 1] ^= 1
        try chunks(corrupt, into: &content)
        try append(["frame": ["inner": hex(record(26, index: 4))]], to: &content)
        try content.write(to: file)

        let result = try RevisionEvidenceReplay.replay(directory: directory, database: db)
        XCTAssertEqual(result.observedByRevision[26], 2)
        XCTAssertEqual(result.structurallyDecodedByRevision[26], 2)
        XCTAssertEqual(result.insertedByRevision[26], 1)
        XCTAssertEqual(result.observedByRevision[22], 1)
        XCTAssertNil(result.structurallyDecodedByRevision[22])
        XCTAssertEqual(result.insertedByRevision[24], 1)
        XCTAssertEqual(result.unsupportedByRevision[23], 1)
        XCTAssertEqual(result.invalidEnvelopes, 1)
        XCTAssertEqual(result.unverifiedResearchMirrors, 1)
        XCTAssertGreaterThan(result.reassemblyBadFrames, 0)
        XCTAssertEqual(result.observedByRevision[23], 1)
        XCTAssertEqual(result.insertedByRevision[23], 1)
        XCTAssertNil(result.structurallyDecodedByRevision[23])
        XCTAssertEqual(result.insertedCount, 4)
        let source = RevisionEvidenceReplay.sourceKey(for: file)
        XCTAssertEqual(try db.researchRevisionEvidenceLatest(source: source, revision: 26), 100)
        XCTAssertNil(try db.revisionEvidenceLatest(source: source, revision: 26), "Research replay must not enter production evidence")        XCTAssertTrue(try db.samples(from: 0, through: 1000).isEmpty)
        XCTAssertNil(try db.metadata("last_history_chunk"))
        XCTAssertNil(try db.metadata("raw-replay-v1:capture.jsonl"))

        let repeatRun = try RevisionEvidenceReplay.replay(directory: directory, database: db)
        XCTAssertEqual(repeatRun.unchangedFiles, 1)
        XCTAssertEqual(repeatRun.insertedCount, 0)
        content.append(0x0a)
        try content.write(to: file)
        let changed = try RevisionEvidenceReplay.replay(directory: directory, database: db)
        XCTAssertEqual(changed.scannedFiles, 1)
        XCTAssertEqual(changed.insertedCount, 0)
    }

    func testSameBasenameCapturesRemainSeparate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        for directory in [a, b] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try HistoryDatabase(url: root.appendingPathComponent("test.sqlite"))
        let first = a.appendingPathComponent("capture.jsonl")
        let second = b.appendingPathComponent("capture.jsonl")
        for (file, index) in [(first, UInt8(1)), (second, UInt8(2))] {
            var data = Data()
            try chunks(Gen5Frame.build(record(26, index: index)), into: &data)
            try data.write(to: file)
        }
        XCTAssertNotEqual(RevisionEvidenceReplay.sourceKey(for: first), RevisionEvidenceReplay.sourceKey(for: second))
        XCTAssertNotEqual(RevisionEvidenceReplay.checkpointKey(for: first), RevisionEvidenceReplay.checkpointKey(for: second))
        XCTAssertEqual(try RevisionEvidenceReplay.replay(directory: a, database: db).insertedCount, 1)
        XCTAssertEqual(try RevisionEvidenceReplay.replay(directory: b, database: db).insertedCount, 1)
        XCTAssertEqual(try RevisionEvidenceReplay.replay(directory: a, database: db).unchangedFiles, 1)
        XCTAssertEqual(try RevisionEvidenceReplay.replay(directory: b, database: db).unchangedFiles, 1)
        XCTAssertEqual(try db.researchRevisionEvidenceLatest(source: RevisionEvidenceReplay.sourceKey(for: first), revision: 26), 100)
        XCTAssertEqual(try db.researchRevisionEvidenceLatest(source: RevisionEvidenceReplay.sourceKey(for: second), revision: 26), 100)    }

    func testSupplementalRoutesCRCArchiveAndIdempotentClosedFileIndex() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("capture.jsonl")
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        var live = [UInt8](repeating: 0, count: 1232)
        live[0] = 0x2b; live[1] = 21; live[16] = 1
        var raw = [UInt8](repeating: 0, count: 32)
        raw[0] = 0x33; raw[16] = 1; raw[18] = 1
        var historical = raw; historical[0] = 0x34
        var ecg = [UInt8](repeating: 0, count: 228)
        ecg[0] = 0x2b; ecg[1] = 17; ecg[24] = 2
        var content = Data()
        for bytes in [live, raw, historical, ecg] {
            try chunks(Gen5Frame.build(bytes), into: &content)
        }
        var bad = Gen5Frame.build(raw); bad[bad.count - 1] ^= 1
        try chunks(bad, into: &content)
        try append(["frame": ["inner": hex(raw)]], to: &content)
        try content.write(to: file)
        let result = try RevisionEvidenceReplay.replay(directory: dir, database: db, onlyFile: file)
        XCTAssertEqual(result.supplementalObservedByType[0x2b], 2)
        XCTAssertEqual(result.supplementalInsertedByType[0x33], 1)
        XCTAssertEqual(result.supplementalInsertedByType[0x34], 1)
        let summary = try SupplementalRoutes.summarize(database: db)
        XCTAssertEqual(summary.decodedByType[0x2b], 2)
        XCTAssertEqual(summary.decodedByType[0x33], 1)
        XCTAssertEqual(summary.decodedByType[0x34], 1)
        XCTAssertEqual(summary.ecgSamples, 2)
        XCTAssertEqual(summary.accelerationSamplesPerAxis, 3)
        XCTAssertTrue(summary.complete)
        XCTAssertTrue(try db.samples(from: 0, through: 1000).isEmpty)
        XCTAssertNil(try db.metadata("last_history_chunk"))
        let repeatResult = try RevisionEvidenceReplay.replay(directory: dir, database: db, onlyFile: file)
        XCTAssertEqual(repeatResult.unchangedFiles, 1)
        XCTAssertTrue(repeatResult.supplementalInsertedByType.isEmpty)
        XCTAssertEqual(try SupplementalRoutes.summarize(database: db), summary)
    }

    func testInvalidChunkBreaksFrameContinuityAndCancelDoesNotCheckpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("capture.jsonl")
        let db = try HistoryDatabase(url: directory.appendingPathComponent("test.sqlite"))
        let frame = Gen5Frame.build(record(26))
        var content = Data()
        let uuid = RevisionEvidenceReplay.dataCharacteristic
        try append(["uuid": uuid, "chunk": hex(Array(frame.prefix(23)))], to: &content)
        try append(["uuid": uuid, "chunk": "invalid"], to: &content)
        try append(["uuid": uuid, "chunk": hex(Array(frame.dropFirst(23)))], to: &content)
        try content.write(to: file)
        let cancelled = try RevisionEvidenceReplay.replay(directory: directory, database: db, shouldContinue: { false })
        XCTAssertTrue(cancelled.cancelled)
        XCTAssertNil(try db.metadata(RevisionEvidenceReplay.checkpointKey(for: file)))
        let result = try RevisionEvidenceReplay.replay(directory: directory, database: db)
        XCTAssertEqual(result.insertedCount, 0)
        XCTAssertNotNil(try db.metadata(RevisionEvidenceReplay.checkpointKey(for: file)))
    }
}

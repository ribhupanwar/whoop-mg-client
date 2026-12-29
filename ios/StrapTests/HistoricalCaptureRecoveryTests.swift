import XCTest
@testable import Strap

final class HistoricalCaptureRecoveryTests: XCTestCase {
    private func row(hr: UInt8 = 67, rr: Int = 900, count: UInt8 = 1, unix: UInt32 = 100,
                     recordIndex: UInt32 = 0, spo2: UInt8? = nil) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0x2F; bytes[1] = 18
        for i in 0..<4 {
            bytes[3+i] = UInt8(truncatingIfNeeded: recordIndex >> (8*i))
            bytes[7+i] = UInt8(truncatingIfNeeded: unix >> (8*i))
        }
        bytes[14] = hr; bytes[15] = count
        if let spo2 { bytes[74] = spo2 }
        if count >= 1 {
            bytes[16] = UInt8(rr & 255); bytes[17] = UInt8(rr >> 8)
        }
        if count >= 2 {
            bytes[18] = bytes[16]; bytes[19] = bytes[17]
        }
        return try JSONSerialization.data(withJSONObject: ["frame": ["inner": bytes.map { String(format: "%02x", $0) }.joined()]])
    }

    func testRecoversSavedFramesAfterInterruptedSync() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var capture = Data("{\"chunk\":\"aa\"}\n".utf8)
        capture.append(try row()); capture.append(Data("\n{\"frame\":".utf8))
        try capture.write(to: directory.appendingPathComponent("capture.jsonl"))
        let recovered = HistoricalCaptureRecovery.read(directory: directory)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.heartRate, 67)
        XCTAssertEqual(recovered.first?.rrIntervalsMS, [900])
    }

    func testRawNotificationChunksRecoverRecordsMissingFromOldFrameParser() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row()))
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F; inner[1] = 18; inner[7] = 100; inner[14] = 67
        var corrupt = Gen5Frame.build([1, 2, 3, 4])
        corrupt[2] = 0; corrupt[3] = 0xF0
        let frame = corrupt + Gen5Frame.build(inner)
        var content = Data()
        for part in [Array(frame.prefix(25)), Array(frame.dropFirst(25))] {
            let line = try JSONSerialization.data(withJSONObject: [
                "uuid": "history", "chunk": part.map { String(format: "%02x", $0) }.joined()
            ])
            content.append(line); content.append(0x0A)
        }
        try content.write(to: directory.appendingPathComponent("raw.jsonl"))
        let recovered = HistoricalCaptureRecovery.read(directory: directory)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.heartRate, sample.heartRate)
        XCTAssertEqual(recovered.first?.unix, sample.unix)
    }

    func testReplayNeverLetsInvalidHRReplaceValidHRWithMoreRR() throws {
        let valid = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row()))
        let invalid = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(hr: 0, count: 2)))
        XCTAssertEqual(HistoricalCaptureRecovery.merged([valid, invalid])[100]?.heartRate, 67)
        XCTAssertEqual(HistoricalCaptureRecovery.merged([invalid, valid])[100]?.heartRate, 67)
    }

    func testDecodedReplayRetainsNewlyArrivedOxygenCandidateInEitherOrder() throws {
        let absent = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(recordIndex: 1)))
        let valid = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(recordIndex: 2, spo2: 96)))
        for rows in [[absent, valid], [valid, absent]] {
            let merged = HistoricalCaptureRecovery.merged(rows)
            XCTAssertEqual(merged[100]?.spo2CandidatePct, 96)
            var window = HistoricalCaptureRecovery.ReplayWindow(windowSeconds: 60, pruneSlack: 8)
            rows.forEach { window.insert($0) }
            XCTAssertEqual(window.result.first?.spo2CandidatePct, 96)
            XCTAssertEqual(Recovery.spo2Summary(window.result).pct, 96)
        }
    }

    func testBoundedReplayMatchesFullMergeWithOutOfOrderDuplicates() throws {
        var window = HistoricalCaptureRecovery.ReplayWindow(windowSeconds: 60, pruneSlack: 8)
        var full: [V18Sample] = []
        for unix in Array(100...1000) + [999, 940, 100, 950, 1000] {
            let sample = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(unix: UInt32(unix))))
            full.append(sample)
            window.insert(sample)
            XCTAssertLessThanOrEqual(window.records.count, 69)
        }
        let expected = HistoricalCaptureRecovery.merged(full).values.filter { $0.unix >= 940 }.sorted { $0.unix < $1.unix }
        XCTAssertEqual(window.result.map(\.unix), expected.map(\.unix))
        XCTAssertEqual(window.result.map(\.heartRate), expected.map(\.heartRate))
    }

    func testStreamingRecoveryResumesAfterCancellationAndCheckpointsStableFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("stream.jsonl")
        var data = Data()
        for unix in 100..<600 {
            data.append(try row(unix: UInt32(unix)))
            data.append(0x0a)
        }
        try data.write(to: file)
        let database = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        var checks = 0
        XCTAssertFalse(try HistoricalCaptureRecovery.replayInto(directory: directory, database: database,
            batchSize: 16, shouldContinue: { checks += 1; return checks < 3 }))
        XCTAssertNil(try database.metadata("raw-replay-v1:stream.jsonl"))
        XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(directory: directory, database: database, batchSize: 16))
        XCTAssertEqual(try database.samples(from: 100, through: 599).count, 500)
        XCTAssertNotNil(try database.metadata("raw-replay-v1:stream.jsonl"))
        XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(directory: directory, database: database, batchSize: 16))
        XCTAssertEqual(try database.samples(from: 100, through: 599).count, 500)
    }

    private func legacyCheckpoint(source: String) -> HistoryDatabase.SyncCheckpoint {
        HistoryDatabase.SyncCheckpoint(
            lastToken: nil, deviceIdentifier: source, durableRecords: 0,
            recordEpoch: 0, lastRecordIndex: nil, newestUnix: nil, oldestUnix: nil,
            missingPackets: 0, sequenceGaps: 0, updatedUnix: 1796000000)
    }

    func testOwnerConfirmedLegacyBackfillReplaysWireAndIsIdempotent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let filename = "capture-20261201-010203-\(UUID().uuidString).jsonl"
        let file = captures.appendingPathComponent(filename)
        let source = "BAND-OWNER-LEGACY"
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        try database.commitSyncCheckpoint(legacyCheckpoint(source: source))
        let checkpoint = try database.latestSyncCheckpoint()

        var inner = [UInt8](repeating: 0, count: 76)
        inner[0] = 0x2F; inner[1] = 26; inner[3] = 1; inner[15] = 100
        let epoch = UInt32(1796000000)
        for i in 0..<4 { inner[7 + i] = UInt8(truncatingIfNeeded: epoch >> (8 * i)) }
        let wire = Gen5Frame.build(inner)
        var content = Data()
        func append(_ object: [String: Any]) throws {
            content.append(try JSONSerialization.data(withJSONObject: object))
            content.append(0x0A)
        }
        for part in [Array(wire.prefix(17)), Array(wire.dropFirst(17))] {
            try append(["uuid": "history", "chunk": part.map { String(format: "%02x", $0) }.joined()])
        }
        try append(["frame": ["inner": inner.map { String(format: "%02x", $0) }.joined()]])
        var asserted = inner
        asserted[3] = 2
        try append(["frame": ["inner": asserted.map { String(format: "%02x", $0) }.joined()]])
        try content.write(to: file)
        let cutoff = Date().addingTimeInterval(60)
        XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(directory: captures, database: database,
                                                                sourceResolver: { _ in nil }))
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [:])
        XCTAssertEqual(try database.captureInventoryEntry(filename: filename)?.status, "isolated_unattributed")

        let registered = try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:])
        XCTAssertEqual(registered, 1)
        let entry = try XCTUnwrap(database.captureInventoryEntry(filename: filename))
        XCTAssertEqual(entry.sourceConfidence, "owner_confirmed_same_band")
        XCTAssertEqual(entry.byteOffset, 0)
        XCTAssertFalse(entry.revisionComplete)
        XCTAssertTrue(entry.v18Complete)
        let initialProgress = try database.ownerLegacyBackfillProgress(source: source)
        XCTAssertEqual(initialProgress.registeredFiles, 1)
        XCTAssertEqual(initialProgress.pendingFiles, 1)
        XCTAssertEqual(initialProgress.insertedRecords, 0)

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil })
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 1)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [26: 1])
        XCTAssertEqual(try database.captureInventoryEntry(filename: filename)?.revisionComplete, true)
        let finishedProgress = try database.ownerLegacyBackfillProgress(source: source)
        XCTAssertEqual(finishedProgress.scannedFiles, 1)
        XCTAssertEqual(finishedProgress.pendingFiles, 0)
        XCTAssertEqual(finishedProgress.insertedRecords, 1)
        XCTAssertEqual(finishedProgress.conflicts, 0)
        XCTAssertEqual(try database.ownerLegacyBackfillProgress(source: "OTHER-BAND").insertedRecords, 0)
        XCTAssertEqual(try Data(contentsOf: file), content)
        XCTAssertEqual(try database.latestSyncCheckpoint(), checkpoint)
        XCTAssertEqual(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:]), 0)
        let repeated = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil })
        XCTAssertEqual(repeated.newlyInsertedRevisionRecords, 0)
        XCTAssertEqual(try database.ownerLegacyBackfillProgress(source: source), finishedProgress)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [26: 1])
    }

    func testOwnerConfirmedBackfillRefusesMixedSourceAndChangedFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-OWNER-A"
        let name = "capture-20261201-010203-\(UUID().uuidString).jsonl"
        let file = captures.appendingPathComponent(name)
        try Data("{}\n".utf8).write(to: file)
        let cutoff = Date().addingTimeInterval(60)
        XCTAssertThrowsError(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:]))
        try database.commitSyncCheckpoint(legacyCheckpoint(source: source))
        XCTAssertThrowsError(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff,
            registry: [name: "BAND-OWNER-B"]))
        XCTAssertNil(try database.attributedSource(forCapture: name))
        XCTAssertEqual(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:]), 1)
        try Data("{\"changed\":true}\n".utf8).write(to: file)
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil })
        XCTAssertFalse(audit.errors.isEmpty)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 0)
        XCTAssertEqual(try database.captureInventoryEntry(filename: name)?.revisionComplete, false)
        try database.registerCaptureSource(filename: "other.jsonl", source: "BAND-OWNER-B")
        XCTAssertThrowsError(try database.validateOwnerLegacyBackfillSource(source))
    }

    /// The PC backup emits chunk-only JSONL (one complete CRC envelope per
    /// row). Constructed fixtures exercise the real recovery/SQLite path;
    /// this does not assert that physical R22 records have been acquired.
    func testPCBackupWireExportReplaysIntoNativeSQLite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = captures.appendingPathComponent("verified-history.jsonl")
        let source = "SYNTHETIC-PC-MG"
        let epoch: UInt32 = 1796000000
        let dbURL = root.appendingPathComponent("history.sqlite")
        let database = try HistoryDatabase(url: dbURL)

        var content = Data()
        func appendWire(_ inner: [UInt8]) throws {
            var wire = Gen5Frame.build(inner)
            // Reproduce the band-to-host direction of the PC export.
            wire[4] = 1
            wire[5] = 0
            var crc: UInt16 = 0xffff
            for byte in wire.prefix(6) {
                crc ^= UInt16(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xa001 : crc >> 1
                }
            }
            wire[6] = UInt8(truncatingIfNeeded: crc)
            wire[7] = UInt8(truncatingIfNeeded: crc >> 8)
            let line = try JSONSerialization.data(withJSONObject: [
                "uuid": "fd4b0005-cce1-4033-93ce-002d5875f58a",
                "chunk": wire.map { String(format: "%02x", $0) }.joined()
            ])
            content.append(line)
            content.append(0x0A)
        }
        func record(revision: UInt8, length: Int, index: UInt32, unix: UInt32) -> [UInt8] {
            var inner = [UInt8](repeating: 0, count: length)
            inner[0] = 0x2F
            inner[1] = revision
            for i in 0..<4 {
                inner[3+i] = UInt8(truncatingIfNeeded: index >> (8*i))
                inner[7+i] = UInt8(truncatingIfNeeded: unix >> (8*i))
            }
            return inner
        }
        try appendWire([0x31, 0, 1] + [UInt8](repeating: 0, count: 37))
        for i in 0..<14 {
            var inner = record(revision: 18, length: 112, index: UInt32(i+1), unix: epoch + UInt32(i))
            inner[14] = 67
            inner[15] = 1
            inner[16] = 0x84
            inner[17] = 0x03
            try appendWire(inner)
        }
        for i in 0..<11 {
            try appendWire([0x30, UInt8(i), 10, 0] + [UInt8](repeating: 0, count: 8))
        }
        for i in 0..<26 {
            try appendWire([0x32, UInt8(i), 2] + [UInt8](repeating: 0, count: 61))
        }
        var end = [UInt8](repeating: 0, count: 24)
        end[0] = 0x31; end[2] = 2; end[9] = 51
        end[13] = 1
        try appendWire(end)

        // A separate synthetic R22 burst checks archival compatibility only.
        try appendWire([0x31, 1, 1] + [UInt8](repeating: 0, count: 37))
        var v22 = record(revision: 22, length: 176, index: 15, unix: epoch + 14)
        v22[13] = 4
        try appendWire(v22)
        end[9] = 1
        end[13] = 2
        try appendWire(end)
        try content.write(to: file, options: .atomic)

        let resolver: (String) -> String? = { name in
            name == file.lastPathComponent ? source : nil
        }
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, batchSize: 4,
            rebuildOpticalBeforeReturn: false, sourceResolver: resolver)
        XCTAssertTrue(audit.completed)
        XCTAssertTrue(audit.errors.isEmpty)
        XCTAssertEqual(audit.recoveredSamples, 14)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 1)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [22: 1])
        let entry = try XCTUnwrap(database.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertEqual(entry.source, source)
        XCTAssertTrue(entry.v18Complete)
        XCTAssertTrue(entry.revisionComplete)
        let reader = try HistoryDatabase(url: dbURL, readOnly: true)
        let samples = try reader.samples(from: Int(epoch), through: Int(epoch)+14)
        XCTAssertEqual(samples.map(\.unix), (0..<14).map { Int(epoch)+$0 })
        XCTAssertTrue(samples.allSatisfy { $0.heartRate == 67 && $0.rrIntervalsMS == [900] })
        let again = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, batchSize: 4,
            rebuildOpticalBeforeReturn: false, sourceResolver: resolver)
        XCTAssertTrue(again.completed)
        XCTAssertEqual(again.newlyInsertedRevisionRecords, 0)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [22: 1])
        XCTAssertEqual(try Data(contentsOf: file), content)
    }

    func testMalformedRowsNeverInventSamples() {
        for text in ["{}", "{", "{\"frame\":{\"inner\":\"xyz\"}}", "{\"frame\":{\"inner\":\"2f12\"}}"] {
            XCTAssertNil(HistoricalCaptureRecovery.decodeLine(Data(text.utf8)))
        }
    }

    private func makeV26WireFrame(unix: UInt32, sequence: UInt32, value: UInt8 = 1) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 76)
        inner[0] = 0x2F
        inner[1] = 26
        for i in 0..<4 {
            inner[3 + i] = UInt8(truncatingIfNeeded: sequence >> (8 * i))
            inner[7 + i] = UInt8(truncatingIfNeeded: unix >> (8 * i))
        }
        inner[15] = value
        return inner
    }

    private func wireChunkLines(frames: [[UInt8]]) throws -> Data {
        var data = Data()
        for inner in frames {
            let wire = Gen5Frame.build(inner)
            let split = max(1, wire.count / 2)
            for part in [Array(wire.prefix(split)), Array(wire.dropFirst(split))] {
                let line = try JSONSerialization.data(withJSONObject: [
                    "uuid": "history",
                    "chunk": part.map { String(format: "%02x", $0) }.joined()
                ])
                data.append(line)
                data.append(0x0A)
            }
        }
        return data
    }

    func testPayloadAnchorRejectsUnprovenWireExtentsWithoutChangingOrdinaryReplay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceA = "SYNTHETIC-WIRE-A"
        let sourceB = "SYNTHETIC-WIRE-B"
        let known = (0..<4).map {
            makeV26WireFrame(unix: UInt32(1_797_000_100 + $0), sequence: UInt32(10 + $0), value: 11)
        }
        let foreign = makeV26WireFrame(unix: 1_797_000_104, sequence: 14, value: 22)
        let rawUnix: UInt32 = 1_797_000_500
        var raw = [UInt8](repeating: 0, count: 112)
        raw[0] = 0x2f; raw[1] = 18; raw[14] = 67; raw[15] = 1
        raw[16] = UInt8(900 & 255); raw[17] = UInt8(900 >> 8)
        for i in 0..<4 { raw[7 + i] = UInt8(truncatingIfNeeded: rawUnix >> (8 * i)) }
        func wire(_ inner: [UInt8], format: UInt8 = 1) -> [UInt8] {
            var bytes = Gen5Frame.build(inner)
            bytes[1] = format; bytes[4] = 1; bytes[5] = 0
            let crc = BandChecksums.crc16Modbus(bytes[0..<6])
            bytes[6] = UInt8(truncatingIfNeeded: crc); bytes[7] = UInt8(crc >> 8)
            return bytes
        }
        let anchorWires = known.map { wire($0) }
        let rawWire = wire(raw)
        let paddedControl = wire([0x30, 0, 1]) // normal word-padding is valid.
        let knownOpaque = wire([0x40, 1, 0, 0] + wire(foreign), format: 2)
        var corruptPayload = wire(foreign); corruptPayload[13] ^= 0x55
        var corruptHeader = wire(foreign); corruptHeader[6] ^= 1
        var corruptOpaque = knownOpaque; corruptOpaque[corruptOpaque.count - 1] ^= 1

        for compact in [true, false] {
            let cases: [(label: String, chunks: [[UInt8]], expectedSource: String?, finalNoNewline: Bool)] = [
                ("fragmented-with-padding", anchorWires + [paddedControl, rawWire], sourceA, true),
                ("known-opaque-boundary", Array(anchorWires.prefix(2)) + [knownOpaque]
                    + Array(anchorWires.dropFirst(2)) + [rawWire], sourceA, false),
                ("bad-payload-between", Array(anchorWires.prefix(2)) + [corruptPayload]
                    + Array(anchorWires.dropFirst(2)) + [rawWire], nil, false),
                ("bad-header-between", Array(anchorWires.prefix(2)) + [corruptHeader]
                    + Array(anchorWires.dropFirst(2)) + [rawWire], nil, false),
                ("bad-format2-between", Array(anchorWires.prefix(2)) + [corruptOpaque]
                    + Array(anchorWires.dropFirst(2)) + [rawWire], nil, false),
                ("garbage-between", Array(anchorWires.prefix(2)) + [[0x01, 0x02, 0x03, 0x04]]
                    + Array(anchorWires.dropFirst(2)) + [rawWire], nil, false),
                // One final complete JSON chunk exercises the trailing decode
                // branch, rather than the earlier newline-terminated scan.
                ("damaged-late-complete-chunk", anchorWires + [corruptPayload + rawWire], nil, true)
            ]
            for item in cases {
                let fixture = root.appendingPathComponent("\(compact)-\(item.label)", isDirectory: true)
                let captures = fixture.appendingPathComponent("captures", isDirectory: true)
                try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
                let database = try HistoryDatabase(url: fixture.appendingPathComponent("history.sqlite"))
                _ = try database.commitRevisionEvidenceBatched(source: sourceA, frames: known)
                _ = try database.commitRevisionEvidenceBatched(source: sourceB, frames: [foreign])
                let url = captures.appendingPathComponent(compact ? "untagged.strapcap" : "untagged.jsonl")
                var content = compact ? CaptureRecord.fileHeader : Data()
                var fragments: [[UInt8]] = []
                for (index, frame) in item.chunks.enumerated() {
                    if index == item.chunks.count - 1 && item.finalNoNewline {
                        fragments.append(frame)
                    } else {
                        let split = max(1, frame.count / 2)
                        fragments.append(Array(frame.prefix(split)))
                        fragments.append(Array(frame.dropFirst(split)))
                    }
                }
                for (index, fragment) in fragments.enumerated() {
                    if compact {
                        try CaptureRecord.append(.chunk, channel: "history",
                            seconds: Double(index) / 10, payload: Data(fragment), to: &content)
                    } else {
                        let row = try JSONSerialization.data(withJSONObject: [
                            "uuid": "history", "chunk": fragment.map { String(format: "%02x", $0) }.joined()
                        ])
                        content.append(row)
                        if !(item.finalNoNewline && index == fragments.count - 1) { content.append(0x0a) }
                    }
                }
                try content.write(to: url)
                let audit = try HistoricalCaptureRecovery.replayIntoAudited(
                    directory: captures, database: database, rebuildOpticalBeforeReturn: false,
                    sourceResolver: { _ in nil })
                XCTAssertTrue(audit.completed, item.label)
                XCTAssertEqual(audit.payloadAnchorAttributedFiles, item.expectedSource == nil ? 0 : 1, item.label)
                XCTAssertEqual(try database.attributedSource(forCapture: url.lastPathComponent), item.expectedSource, item.label)
                // Even rejected anchor ownership never inhibits ordinary raw
                // V18 recovery or alters the original capture and evidence.
                let samples = try database.samples(from: Int(rawUnix), through: Int(rawUnix))
                XCTAssertEqual(samples.count, 1, item.label)
                XCTAssertEqual(samples.first?.heartRate, 67, item.label)
                XCTAssertEqual(try database.revisionEvidenceCounts(source: sourceA)[26], 4, item.label)
                XCTAssertEqual(try database.revisionEvidenceCounts(source: sourceB)[26], 1, item.label)
                XCTAssertEqual(try Data(contentsOf: url), content, item.label)
            }
        }
    }

    func testMultiSourceIndependentPayloadAnchorRecoveryAndUnresolvedIsolation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let sourceA = "BAND-MULTI-A"
        let sourceB = "BAND-MULTI-B"
        try database.commitSyncCheckpoint(legacyCheckpoint(source: sourceA))

        let anchorFramesA = (0..<4).map { makeV26WireFrame(unix: UInt32(1_797_000_100 + $0), sequence: UInt32(10 + $0), value: 11) }
        let anchorFramesB = (0..<3).map { makeV26WireFrame(unix: UInt32(1_797_000_200 + $0), sequence: UInt32(20 + $0), value: 22) }
        let newFrameB = makeV26WireFrame(unix: 1_797_000_205, sequence: 25, value: 23)
        let unresolvedFrames = (0..<3).map { makeV26WireFrame(unix: UInt32(1_796_000_100 + $0), sequence: UInt32(1 + $0), value: 33) }

        _ = try database.commitRevisionEvidenceBatched(source: sourceA, frames: anchorFramesA)
        _ = try database.commitRevisionEvidenceBatched(source: sourceB, frames: anchorFramesB)

        // Unattributed capture belonging to secondary source B (with 3 anchored frames across 3 epochs + 1 un-persisted frame).
        let capB = captures.appendingPathComponent("unattributed-b.jsonl")
        try wireChunkLines(frames: anchorFramesB + [newFrameB]).write(to: capB)

        // Unattributed capture with zero DB anchors must remain isolated_unattributed (never forced to paired Band A).
        let capUnresolved = captures.appendingPathComponent("unattributed-none.jsonl")
        try wireChunkLines(frames: unresolvedFrames).write(to: capUnresolved)

        // Asserted mirror-only file without wire-CRC chunks must never qualify for payload-anchor attribution.
        let capMirrorOnly = captures.appendingPathComponent("unattributed-mirror.jsonl")
        var mirrorData = Data()
        for inner in anchorFramesA {
            let line = try JSONSerialization.data(withJSONObject: [
                "frame": ["inner": inner.map { String(format: "%02x", $0) }.joined()]
            ])
            mirrorData.append(line)
            mirrorData.append(0x0A)
        }
        try mirrorData.write(to: capMirrorOnly)

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil }
        )
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.payloadAnchorAttributedFiles, 1)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 1)

        let entryB = try XCTUnwrap(database.captureInventoryEntry(filename: capB.lastPathComponent))
        XCTAssertEqual(entryB.source, sourceB)
        XCTAssertEqual(entryB.sourceConfidence, "verified_payload_anchor")
        XCTAssertEqual(entryB.status, "completed")
        XCTAssertTrue(entryB.revisionComplete)

        XCTAssertEqual(try database.revisionEvidenceCounts(source: sourceB)[26], 4)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: sourceA)[26], 4)

        let entryUnresolved = try XCTUnwrap(database.captureInventoryEntry(filename: capUnresolved.lastPathComponent))
        XCTAssertNil(entryUnresolved.source)
        XCTAssertEqual(entryUnresolved.status, "isolated_unattributed")

        let entryMirror = try XCTUnwrap(database.captureInventoryEntry(filename: capMirrorOnly.lastPathComponent))
        XCTAssertNil(entryMirror.source)
        XCTAssertEqual(entryMirror.status, "isolated_unattributed")
    }

    func testSourceConflictsAndAmbiguousAnchorsRefuseSilentReassignment() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let suite = "ConflictRegistry-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        XCTAssertEqual(
            CaptureSourceRegistry.register(filename: "cap-conflict.jsonl", source: "BAND-1", defaults: defaults, database: database),
            .registered
        )
        XCTAssertEqual(
            CaptureSourceRegistry.register(filename: "cap-conflict.jsonl", source: "BAND-2", defaults: defaults, database: database),
            .conflict(existing: "BAND-1")
        )
        XCTAssertEqual(CaptureSourceRegistry.source(for: "cap-conflict.jsonl", defaults: defaults, database: database), "BAND-1")
        XCTAssertThrowsError(try database.registerCaptureSource(filename: "cap-conflict.jsonl", source: "BAND-2"))
        XCTAssertEqual(try database.attributedSource(forCapture: "cap-conflict.jsonl"), "BAND-1")

        // Ambiguous anchor (same payload present under two sources) must never attribute.
        let sharedFrames = (0..<3).map { makeV26WireFrame(unix: UInt32(1_797_100_000 + $0), sequence: UInt32(100 + $0), value: 44) }
        _ = try database.commitRevisionEvidenceBatched(source: "BAND-1", frames: sharedFrames)
        _ = try database.commitRevisionEvidenceBatched(source: "BAND-2", frames: sharedFrames)

        let ambiguousFile = captures.appendingPathComponent("ambiguous-shared.jsonl")
        try wireChunkLines(frames: sharedFrames).write(to: ambiguousFile)

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil }
        )
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.payloadAnchorAttributedFiles, 0)
        XCTAssertNil(try database.attributedSource(forCapture: ambiguousFile.lastPathComponent))
        XCTAssertEqual(try database.captureInventoryEntry(filename: ambiguousFile.lastPathComponent)?.status, "isolated_unattributed")
    }

    func testInterruptedRecoveryLegitimateGrowthAndFileReplacementSafety() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-GROWTH"

        let initialFrames = (0..<12).map { makeV26WireFrame(unix: UInt32(1_797_200_000 + $0), sequence: UInt32(1 + $0), value: 55) }
        let file = captures.appendingPathComponent("capture-growth.jsonl")
        let initialData = try wireChunkLines(frames: initialFrames)
        try initialData.write(to: file)
        try database.registerCaptureSource(filename: file.lastPathComponent, source: source)

        // Interrupt recovery mid-file, then finish.
        var checks = 0
        let interrupted = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, batchSize: 4, shouldContinue: { checks += 1; return checks < 4 }
        )
        XCTAssertFalse(interrupted.completed)
        let midEntry = try XCTUnwrap(database.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertGreaterThan(midEntry.prefixBytes, 0)
        XCTAssertNotNil(midEntry.prefixSha256)

        let completed = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertTrue(completed.completed)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 12)

        // Legitimate append-only growth must resume and ingest appended frames.
        let appendedFrames = (12..<16).map { makeV26WireFrame(unix: UInt32(1_797_200_000 + $0), sequence: UInt32(1 + $0), value: 56) }
        var grownData = initialData
        grownData.append(try wireChunkLines(frames: appendedFrames))
        try grownData.write(to: file)

        let grownAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertTrue(grownAudit.completed)
        XCTAssertEqual(grownAudit.skippedChangedOrReplacedFiles, 0)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 16)

        // Actual file replacement (different prefix bytes) must be rejected and preserve DB records.
        let replacedFrames = (0..<20).map { makeV26WireFrame(unix: UInt32(1_797_300_000 + $0), sequence: UInt32(500 + $0), value: 77) }
        try wireChunkLines(frames: replacedFrames).write(to: file)

        let replacedAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertEqual(replacedAudit.skippedChangedOrReplacedFiles, 1)
        XCTAssertFalse(replacedAudit.errors.isEmpty)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 16)
    }

    func testPassiveLiveInventoryReconcilesSizeWithoutPromotingPassiveFrames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        let passiveDir = captures.appendingPathComponent("passive-live", isDirectory: true)
        try FileManager.default.createDirectory(at: passiveDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-PASSIVE"
        let spool = PassiveLiveWireCapture()
        let v26Wire = Gen5Frame.build(makeV26WireFrame(unix: 1_797_400_000, sequence: 1, value: 88))

        var openedURL: URL?
        let admission = spool.record(
            Data(v26Wire),
            channel: "fd4b0005-cce1-4033-93ce-002d5875f58a",
            source: source,
            directory: passiveDir,
            onOpen: { url in
                openedURL = url
                try? database.registerCaptureSource(filename: url.lastPathComponent, source: source)
            }
        )
        XCTAssertEqual(admission, .admitted)
        let flushedExp = expectation(description: "passive live flush")
        spool.flushToDisk { _ in flushedExp.fulfill() }
        wait(for: [flushedExp], timeout: 5)
        spool.close()

        let fileURL = try XCTUnwrap(openedURL)
        let initialEntry = try XCTUnwrap(database.captureInventoryEntry(filename: fileURL.lastPathComponent))
        XCTAssertEqual(initialEntry.fileSize, 0)
        XCTAssertEqual(initialEntry.status, "pending")

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.passiveLiveReconciledFiles, 1)
        XCTAssertEqual(audit.filesProcessed, 0)

        let updatedEntry = try XCTUnwrap(database.captureInventoryEntry(filename: fileURL.lastPathComponent))
        let diskSize = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber).int64Value
        XCTAssertEqual(updatedEntry.fileSize, diskSize)
        XCTAssertGreaterThan(updatedEntry.fileSize, 0)
        XCTAssertEqual(updatedEntry.status, "passive_live_retained")
        XCTAssertEqual(updatedEntry.prefixBytes, diskSize)
        XCTAssertNotNil(updatedEntry.prefixSha256)
        XCTAssertTrue(try database.revisionEvidenceCounts(source: source).isEmpty)
    }

    func testNestedTransactionInOwnerConfirmedLegacySourcesAndConflictErrorDurability() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let ownerSource = "BAND-NESTED-OWNER"
        try database.commitSyncCheckpoint(legacyCheckpoint(source: ownerSource))

        let cap1 = captures.appendingPathComponent("capture-20261202-010203-\(UUID().uuidString).jsonl")
        let cap2 = captures.appendingPathComponent("capture-20261202-010204-\(UUID().uuidString).jsonl")
        let f1 = makeV26WireFrame(unix: 1_797_500_000, sequence: 1, value: 11)
        let f2 = makeV26WireFrame(unix: 1_797_500_010, sequence: 2, value: 12)
        try wireChunkLines(frames: [f1]).write(to: cap1)
        try wireChunkLines(frames: [f2]).write(to: cap2)

        // Nested savepoint transaction inside registerOwnerConfirmedLegacySources -> registerCaptureSource must succeed atomically.
        let count = try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: ownerSource, cutoff: Date().addingTimeInterval(60), registry: [:]
        )
        XCTAssertEqual(count, 2)
        XCTAssertEqual(try database.attributedSource(forCapture: cap1.lastPathComponent), ownerSource)
        XCTAssertEqual(try database.attributedSource(forCapture: cap2.lastPathComponent), ownerSource)

        // Conflicting registration must throw while durably persisting `last_error` (not rolled back).
        XCTAssertThrowsError(try database.registerCaptureSource(filename: cap1.lastPathComponent, source: "BAND-OTHER"))
        XCTAssertEqual(try database.attributedSource(forCapture: cap1.lastPathComponent), ownerSource)
        let entry1 = try XCTUnwrap(database.captureInventoryEntry(filename: cap1.lastPathComponent))
        XCTAssertNotNil(entry1.lastError)
    }

    func testMetadataOnlyCheckpointsSeparateRetentionFromReplayAndClearStaleCompletionOnGrowth() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-RETENTION"

        let metaOnlyFile = captures.appendingPathComponent("capture-meta-only.jsonl")
        let metaFrames = (0..<3).map { makeV26WireFrame(unix: UInt32(1_797_600_000 + $0), sequence: UInt32(1 + $0), value: 31) }
        let metaData = try wireChunkLines(frames: metaFrames)
        try metaData.write(to: metaOnlyFile)
        let metaSnap = try HistoryDatabase.verifiedPrefixSnapshot(
            of: metaOnlyFile, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(metaData.count)
        )
        try database.checkpointCaptureFileMetadata(
            filename: metaOnlyFile.lastPathComponent,
            source: source,
            fileSize: metaSnap.fileSize,
            modifiedUnix: Date().timeIntervalSince1970,
            prefixBytes: metaSnap.prefixBytes,
            prefixSha256: metaSnap.prefixSha256,
            status: "completed",
            priorPrefixVerified: true
        )
        let rawCheckpoint = try XCTUnwrap(database.captureInventoryEntry(filename: metaOnlyFile.lastPathComponent))
        XCTAssertEqual(rawCheckpoint.retainedBytes, metaSnap.fileSize)
        XCTAssertEqual(rawCheckpoint.byteOffset, 0)
        XCTAssertEqual(rawCheckpoint.decodedOffset, 0)
        XCTAssertEqual(rawCheckpoint.committedOffset, 0)
        XCTAssertNotEqual(rawCheckpoint.status, "completed")
        XCTAssertFalse(rawCheckpoint.revisionComplete)

        // Complete initial replay of the file, then append more bytes and issue a metadata checkpoint.
        let initialAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertTrue(initialAudit.completed)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 3)
        let doneEntry = try XCTUnwrap(database.captureInventoryEntry(filename: metaOnlyFile.lastPathComponent))
        XCTAssertTrue(doneEntry.revisionComplete)
        XCTAssertEqual(doneEntry.committedOffset, metaSnap.fileSize)
        XCTAssertEqual(doneEntry.decodedOffset, metaSnap.fileSize)

        let extraFrames = (3..<5).map { makeV26WireFrame(unix: UInt32(1_797_600_000 + $0), sequence: UInt32(1 + $0), value: 32) }
        var grownData = metaData
        grownData.append(try wireChunkLines(frames: extraFrames))
        try grownData.write(to: metaOnlyFile)
        let grownSnap = try HistoryDatabase.verifiedPrefixSnapshot(
            of: metaOnlyFile,
            expectedPriorBytes: doneEntry.prefixBytes,
            expectedPriorSha256: doneEntry.prefixSha256,
            targetPrefixBytes: Int64(grownData.count)
        )
        try database.checkpointCaptureFileMetadata(
            filename: metaOnlyFile.lastPathComponent,
            source: source,
            fileSize: grownSnap.fileSize,
            modifiedUnix: Date().timeIntervalSince1970 + 5,
            prefixBytes: grownSnap.prefixBytes,
            prefixSha256: grownSnap.prefixSha256,
            status: "open",
            priorPrefixVerified: true
        )
        let afterGrowth = try XCTUnwrap(database.captureInventoryEntry(filename: metaOnlyFile.lastPathComponent))
        XCTAssertEqual(afterGrowth.retainedBytes, grownSnap.fileSize)
        XCTAssertEqual(afterGrowth.committedOffset, metaSnap.fileSize)
        XCTAssertEqual(afterGrowth.decodedOffset, metaSnap.fileSize)
        XCTAssertEqual(afterGrowth.byteOffset, metaSnap.fileSize)
        XCTAssertFalse(afterGrowth.v18Complete)
        XCTAssertFalse(afterGrowth.revisionComplete)
        XCTAssertNotEqual(afterGrowth.status, "completed")

        let resumeAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertTrue(resumeAudit.completed)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 5)
    }

    func testEqualCapturePrefixDigestReusePreservesValidationAndAppendTargets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("prefix.fixture")
        // Cross the 256 KiB read boundary; these bytes are synthetic and are
        // interpreted only by the existing streaming prefix verifier.
        let original = Data(repeating: 0x5A, count: 256 * 1024 + 37)
        try original.write(to: file)
        let prior = Int64(original.count)
        let digest = try XCTUnwrap(HistoryDatabase.prefixSHA256(of: file, byteCount: prior))
        let equal = try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: prior
        )
        XCTAssertEqual(equal.fileSize, prior)
        XCTAssertEqual(equal.prefixBytes, prior)
        XCTAssertEqual(equal.prefixSha256, digest)
        let unbound = try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: prior
        )
        XCTAssertEqual(unbound.prefixSha256, digest)

        let appended = Data(repeating: 0x2F, count: 1024)
        let handle = try FileHandle(forWritingTo: file)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()
        let target = prior + Int64(appended.count)
        let targetDigest = try XCTUnwrap(HistoryDatabase.prefixSHA256(of: file, byteCount: target))
        let samePriorAfterAppend = try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: prior
        )
        XCTAssertEqual(samePriorAfterAppend.fileSize, target)
        XCTAssertEqual(samePriorAfterAppend.prefixSha256, digest)
        let grown = try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: target
        )
        XCTAssertEqual(grown.prefixBytes, target)
        XCTAssertEqual(grown.prefixSha256, targetDigest)
        let empty = try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: 0
        )
        XCTAssertEqual(empty.fileSize, target)
        XCTAssertNil(empty.prefixSha256)
        XCTAssertThrowsError(try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: nil, targetPrefixBytes: prior
        ))
        XCTAssertThrowsError(try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: prior - 1
        ))
        XCTAssertThrowsError(try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: target + 1
        ))

        let previousModified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        var changed = original + appended
        changed[256 * 1024] ^= 1
        try changed.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: previousModified], ofItemAtPath: file.path)
        XCTAssertThrowsError(try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: prior
        ), "An equal target length must never trust the prior digest without re-reading the bytes")
        XCTAssertThrowsError(try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: prior, expectedPriorSha256: digest, targetPrefixBytes: target
        ))
        XCTAssertEqual(try Data(contentsOf: file), changed, "Verification must not modify evidence")
    }

    func testPrefixIntegrityRejectsMismatchedPriorPrefixAndSameSizeReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-PREFIX"
        let file = captures.appendingPathComponent("capture-prefix.jsonl")
        let frames = (0..<4).map { makeV26WireFrame(unix: UInt32(1_797_700_000 + $0), sequence: UInt32(1 + $0), value: 41) }
        let original = try wireChunkLines(frames: frames)
        try original.write(to: file)
        let snap1 = try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(original.count)
        )

        // Never allow positive prefixBytes without digest, or unverified advancement over existing prefix.
        XCTAssertThrowsError(try database.checkpointCaptureFileMetadata(
            filename: file.lastPathComponent, source: source, fileSize: snap1.fileSize,
            modifiedUnix: 1000, prefixBytes: snap1.fileSize, prefixSha256: nil, status: "open"
        ))
        try database.checkpointCaptureFileMetadata(
            filename: file.lastPathComponent, source: source, fileSize: snap1.fileSize,
            modifiedUnix: 1000, prefixBytes: snap1.prefixBytes, prefixSha256: snap1.prefixSha256, status: "open",
            priorPrefixVerified: true
        )
        XCTAssertThrowsError(try database.checkpointCaptureFileMetadata(
            filename: file.lastPathComponent, source: source, fileSize: snap1.fileSize + 100,
            modifiedUnix: 1001, prefixBytes: snap1.fileSize + 100, prefixSha256: snap1.prefixSha256, status: "open",
            priorPrefixVerified: false
        ))

        // Overwrite with exact same-size different bytes: both verifiedPrefixSnapshot and checkpoint must reject & preserve old digest.
        let replacementFrames = (0..<4).map { makeV26WireFrame(unix: UInt32(1_797_700_500 + $0), sequence: UInt32(50 + $0), value: 99) }
        var replaced = try wireChunkLines(frames: replacementFrames)
        if replaced.count > original.count {
            replaced = replaced.prefix(original.count)
        } else if replaced.count < original.count {
            replaced.append(Data(repeating: 0x20, count: original.count - replaced.count))
        }
        XCTAssertEqual(replaced.count, original.count)
        try replaced.write(to: file)

        XCTAssertThrowsError(try HistoryDatabase.verifiedPrefixSnapshot(
            of: file, expectedPriorBytes: snap1.prefixBytes, expectedPriorSha256: snap1.prefixSha256,
            targetPrefixBytes: Int64(replaced.count)
        ))
        let sameSizeSha = try HistoryDatabase.prefixSHA256(of: file, byteCount: Int64(replaced.count))
        XCTAssertThrowsError(try database.checkpointCaptureFileMetadata(
            filename: file.lastPathComponent, source: source, fileSize: Int64(replaced.count),
            modifiedUnix: 1002, prefixBytes: Int64(replaced.count), prefixSha256: sameSizeSha, status: "open",
            priorPrefixVerified: true
        ))
        let entry = try XCTUnwrap(database.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertEqual(entry.prefixSha256, snap1.prefixSha256)
        XCTAssertNotNil(entry.lastError)

        // Modified mtime + same-size replacement must also be skipped by recovery.
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: database)
        XCTAssertEqual(audit.skippedChangedOrReplacedFiles, 1)
        XCTAssertTrue(try database.revisionEvidenceCounts(source: source).isEmpty)
    }

    func testPayloadAnchorSafetyRejectsMixedCorruptedOpenStreamAndPreventsRecursiveInference() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let sourceA = "BAND-ANCHOR-SAFE"
        let anchorFrames = (0..<3).map { makeV26WireFrame(unix: UInt32(1_797_800_000 + $0), sequence: UInt32(1 + $0), value: 11) }
        _ = try database.commitRevisionEvidenceBatched(source: sourceA, frames: anchorFrames)

        // 1. Mixed-session capture (3 anchored frames + 1 outlier frame +5000s away) must stay isolated.
        let mixedFile = captures.appendingPathComponent("anchor-mixed-session.jsonl")
        let outlier = makeV26WireFrame(unix: 1_797_805_000, sequence: 99, value: 12)
        try wireChunkLines(frames: anchorFrames + [outlier]).write(to: mixedFile)

        // 2. Open/incomplete multi-chunk reassembler tail must stay isolated.
        let openTailFile = captures.appendingPathComponent("anchor-open-tail.jsonl")
        var openData = try wireChunkLines(frames: anchorFrames)
        let partialWire = Array(Gen5Frame.build(makeV26WireFrame(unix: 1_797_800_004, sequence: 5, value: 13)).prefix(12))
        let halfLine = try JSONSerialization.data(withJSONObject: [
            "uuid": "history",
            "chunk": partialWire.map { String(format: "%02x", $0) }.joined()
        ])
        openData.append(halfLine)
        openData.append(0x0A)
        try openData.write(to: openTailFile)

        // 3. Low anchor coverage (<50% anchored) must stay isolated.
        let lowRatioFile = captures.appendingPathComponent("anchor-low-ratio.jsonl")
        let extraSameSession = (3..<7).map { makeV26WireFrame(unix: UInt32(1_797_800_000 + $0), sequence: UInt32(10 + $0), value: 14) }
        try wireChunkLines(frames: anchorFrames + extraSameSession).write(to: lowRatioFile)

        // 4. Clean capture anchored from runtime evidence writes new inferred frames with `inferred_anchor` provenance.
        let inferredNewFrames = (0..<3).map { makeV26WireFrame(unix: UInt32(1_797_800_020 + $0), sequence: UInt32(30 + $0), value: 15) }
        let cleanAnchorFile = captures.appendingPathComponent("anchor-clean-primary.jsonl")
        try wireChunkLines(frames: anchorFrames + Array(inferredNewFrames.prefix(2))).write(to: cleanAnchorFile)

        let pass1 = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil }
        )
        XCTAssertTrue(pass1.completed)
        XCTAssertEqual(pass1.payloadAnchorAttributedFiles, 1)
        XCTAssertEqual(try database.captureInventoryEntry(filename: cleanAnchorFile.lastPathComponent)?.source, sourceA)
        XCTAssertNil(try database.attributedSource(forCapture: mixedFile.lastPathComponent))
        XCTAssertNil(try database.attributedSource(forCapture: openTailFile.lastPathComponent))
        XCTAssertNil(try database.attributedSource(forCapture: lowRatioFile.lastPathComponent))

        // 5. Commit 3rd inferred frame via inferred_anchor provenance, then test a capture matching ONLY inferred rows:
        // must NOT recursively attribute another capture!
        _ = try database.commitRevisionEvidenceBatchedAudited(
            source: sourceA, frames: [inferredNewFrames[2]], provenance: "inferred_anchor"
        )
        let recursiveFile = captures.appendingPathComponent("anchor-recursive-attempt.jsonl")
        let recursiveCandidateFrame = makeV26WireFrame(unix: 1_797_800_025, sequence: 39, value: 16)
        try wireChunkLines(frames: inferredNewFrames + [recursiveCandidateFrame]).write(to: recursiveFile)

        let pass2 = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil }
        )
        XCTAssertTrue(pass2.completed)
        XCTAssertEqual(pass2.payloadAnchorAttributedFiles, 0)
        XCTAssertNil(try database.attributedSource(forCapture: recursiveFile.lastPathComponent))
        XCTAssertEqual(try database.captureInventoryEntry(filename: recursiveFile.lastPathComponent)?.status, "isolated_unattributed")
    }

    func testHyperSyncBudgetBoundsRecoveryAndAvoidsRepeatedPerBatchPrefixHashing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-HYPERSYNC"

        for idx in 0..<4 {
            let baseUnix = UInt32(1_797_900_000 + idx * 100)
            let value = UInt8(idx + 1)
            let frames = (0..<60).map { j in
                let unix = baseUnix + UInt32(j)
                let sequence = UInt32(1 + j)
                return makeV26WireFrame(unix: unix, sequence: sequence, value: value)
            }
            let file = captures.appendingPathComponent(String(format: "capture-hs-%02d.jsonl", idx))
            try wireChunkLines(frames: frames).write(to: file)
            try database.registerCaptureSource(filename: file.lastPathComponent, source: source)
        }

        let boundedBudget = HistoricalCaptureRecovery.ReplayBudget(
            maxFilesPerPass: 2,
            maxBytesPerPass: 24 * 1024,
            maxWallTimeSeconds: 5.0
        )
        let slice1 = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, batchSize: 16, budget: boundedBudget
        )
        XCTAssertFalse(slice1.completed)
        XCTAssertLessThanOrEqual(slice1.filesProcessed, 2)
        XCTAssertGreaterThanOrEqual(slice1.remainingPendingFiles, 2)

        // Small-batch full drain must complete rapidly without per-batch full-file re-hashing.
        let start = ProcessInfo.processInfo.systemUptime
        var slices = 0
        while true {
            slices += 1
            let audit = try HistoricalCaptureRecovery.replayIntoAudited(
                directory: captures, database: database, batchSize: 16, budget: boundedBudget
            )
            if audit.completed { break }
            XCTAssertLessThan(slices, 20)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertLessThan(elapsed, 5.0)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 240)
    }

    func testReplayWallAllowanceStartsAfterRequiredCaptureDiscovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-REPLAY-WALL-ALLOWANCE"
        let channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"

        func createCapture(_ filename: String, unix: UInt32, sequence: UInt32) throws -> (URL, Data) {
            var data = CaptureRecord.fileHeader
            // The first complete marker advances a safe checkpoint but adds no
            // decoded rows. An already-expired wall allowance used to stop here.
            try CaptureRecord.append(.marker, channel: channel, seconds: 0,
                                     payload: Data("synthetic marker".utf8), to: &data)
            let frame = makeV26WireFrame(unix: unix, sequence: sequence, value: 11)
            let wire = Gen5Frame.build(frame)
            let split = wire.count / 2
            for part in [Data(wire.prefix(split)), Data(wire.dropFirst(split))] {
                try CaptureRecord.append(.chunk, channel: channel, seconds: 1,
                                         payload: part, to: &data)
            }
            let file = captures.appendingPathComponent(filename)
            try data.write(to: file)
            try database.registerCaptureSource(filename: filename, source: source)
            return (file, data)
        }

        let (completedFile, completedBytes) = try createCapture(
            "complete.strapcap", unix: 1_797_800_000, sequence: 1)
        let initial = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, rebuildOpticalBeforeReturn: false,
            sourceResolver: { _ in source })
        XCTAssertTrue(initial.completed)
        XCTAssertEqual(initial.filesProcessed, 1)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 1)
        let completedEntry = try XCTUnwrap(database.captureInventoryEntry(filename: completedFile.lastPathComponent))
        XCTAssertEqual(completedEntry.prefixBytes, Int64(completedBytes.count))
        XCTAssertEqual(completedEntry.committedOffset, Int64(completedBytes.count))

        let (pending, pendingBytes) = try createCapture("pending.strapcap", unix: 1_797_800_100, sequence: 2)
        let budget = HistoricalCaptureRecovery.ReplayBudget(maxFilesPerPass: 16,
            maxBytesPerPass: 4 * 1024 * 1024, maxWallTimeSeconds: 0.75)
        let started = ProcessInfo.processInfo.systemUptime
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, budget: budget,
            rebuildOpticalBeforeReturn: false,
            sourceResolver: { filename in
                // Existing source resolution is invoked inside discovery,
                // before verified-prefix comparison and the completed-file skip.
                if filename == completedFile.lastPathComponent {
                    Thread.sleep(forTimeInterval: 0.85)
                }
                return source
            })
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - started, 0.75)
        XCTAssertTrue(audit.completed, "Required discovery must not consume the entire decode allowance")
        XCTAssertEqual(audit.filesProcessed, 1)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 1)
        XCTAssertEqual(audit.failedTransactions, 0)
        let pendingEntry = try XCTUnwrap(database.captureInventoryEntry(filename: pending.lastPathComponent))
        XCTAssertEqual(pendingEntry.committedOffset, Int64(pendingBytes.count))
        XCTAssertEqual(pendingEntry.prefixBytes, Int64(pendingBytes.count))
        XCTAssertTrue(pendingEntry.v18Complete && pendingEntry.revisionComplete)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 2)

        // Cancellation is still incomplete and must not advance the next file.
        let (cancelled, cancelledBytes) = try createCapture("cancelled.strapcap",
            unix: 1_797_800_200, sequence: 3)
        let cancelledAudit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, budget: budget,
            rebuildOpticalBeforeReturn: false,
            sourceResolver: { _ in source }, shouldContinue: { false })
        XCTAssertFalse(cancelledAudit.completed)
        XCTAssertEqual(cancelledAudit.filesProcessed, 0)
        XCTAssertEqual(cancelledAudit.bytesProcessed, 0)
        let cancelledEntry = try XCTUnwrap(database.captureInventoryEntry(filename: cancelled.lastPathComponent))
        XCTAssertEqual(cancelledEntry.committedOffset, 0)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source)[26], 2)
        XCTAssertEqual(try Data(contentsOf: completedFile), completedBytes)
        XCTAssertEqual(try Data(contentsOf: pending), pendingBytes)
        XCTAssertEqual(try Data(contentsOf: cancelled), cancelledBytes)
    }

}

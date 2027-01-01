import Foundation
import XCTest
@testable import Strap

final class CaptureWriterTests: XCTestCase {
    func testPassiveWireSpoolPreservesUnknownAndSplitNotificationsWithExactQuota() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let channel = "data"
        let inner: [UInt8] = [0x2F, 28, 0x80, 0x00] + (0..<64).map { UInt8($0) }
        let first = Gen5Frame.build(inner)
        let head = Data(first.prefix(12))
        let tail = Data(first.dropFirst(12))
        let charge = CaptureRecord.fileHeader.count + first.count + 2 * (channel.utf8.count + 20)
        let spool = PassiveLiveWireCapture(archiveLimitBytes: charge)
        var paths: [URL] = []
        XCTAssertEqual(spool.record(head, channel: channel, source: "BAND-A", directory: dir,
                                    onOpen: { paths.append($0) }), .admitted)
        XCTAssertEqual(spool.record(tail, channel: channel, source: "BAND-A", directory: dir,
                                    onOpen: { paths.append($0) }), .admitted)
        XCTAssertEqual(paths.count, 1)
        let path = try XCTUnwrap(paths.first)
        let durable = expectation(description: "Passive wire bytes fsynced")
        spool.flushToDisk { success in
            XCTAssertTrue(success)
            durable.fulfill()
        }
        wait(for: [durable], timeout: 10)
        let data = try Data(contentsOf: path)
        XCTAssertEqual(data.count, charge)
        var offset = CaptureRecord.fileHeader.count
        guard case let .entry(a) = CaptureRecord.read(data, at: &offset),
              case let .entry(b) = CaptureRecord.read(data, at: &offset) else {
            return XCTFail("Missing compact wire records")
        }
        XCTAssertEqual(a.kind, .chunk)
        XCTAssertEqual(b.kind, .chunk)
        XCTAssertEqual(a.channel, channel)
        XCTAssertEqual(a.payload, head)
        XCTAssertEqual(b.payload, tail)
        XCTAssertEqual(offset, data.endIndex)
        let reassembler = FrameReassembler()
        XCTAssertTrue(reassembler.feed(a.payload).isEmpty)
        XCTAssertEqual(reassembler.feed(b.payload), [inner])
        XCTAssertEqual(spool.record(Data([1]), channel: channel, source: "BAND-A", directory: dir), .archiveQuota)
        XCTAssertFalse(spool.hasOpenWriter)
        // Across app restarts, actual on-disk bytes count towards the cap.
        let reopened = PassiveLiveWireCapture(archiveLimitBytes: charge)
        XCTAssertEqual(reopened.record(Data([2]), channel: channel, source: "BAND-A", directory: dir), .archiveQuota)
        XCTAssertEqual(try Data(contentsOf: path), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }

    func testPassiveWireSpoolSeparatesSourcesAndReservesQueuedBytesAcrossSegments() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let chunk = Data([1, 2, 3])
        let cost = CaptureRecord.fileHeader.count + chunk.count + 20 + 4
        let spool = PassiveLiveWireCapture(archiveLimitBytes: 2 * cost)
        var files: [URL] = []
        XCTAssertEqual(spool.record(chunk, channel: "data", source: "A", directory: dir,
                                    onOpen: { files.append($0) }), .admitted)
        XCTAssertEqual(spool.record(chunk, channel: "data", source: "B", directory: dir,
                                    onOpen: { files.append($0) }), .admitted)
        XCTAssertEqual(Set(files).count, 2)
        let durable = expectation(description: "Second source flushed")
        spool.flushToDisk { ok in
            XCTAssertTrue(ok)
            durable.fulfill()
        }
        wait(for: [durable], timeout: 10)
        XCTAssertEqual(spool.record(chunk, channel: "data", source: "B", directory: dir), .archiveQuota)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2)
    }

    func testBulkCaptureIsDurableBeforeFlushCompletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory))
        let bytes = Array(UInt8.min...UInt8.max)
        for _ in 0..<2000 {
            writer.chunk(Data(bytes), uuid: "test")
            writer.frame(bytes, uuid: "test")
        }
        let saved = expectation(description: "All queued records synced before ACK")
        writer.flushToDisk { success in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(success)
            do {
                let lines = try Data(contentsOf: writer.url).split(separator: 0x0A)
                XCTAssertEqual(lines.count, 4000)
                for index in stride(from: 0, to: lines.count, by: 2) {
                    let chunk = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[index])) as? [String: Any])
                    let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[index + 1])) as? [String: Any])
                    let frame = try XCTUnwrap(row["frame"] as? [String: Any])
                    let hex = try XCTUnwrap(chunk["chunk"] as? String)
                    XCTAssertEqual(hex.count, 512)
                    XCTAssertTrue(hex.hasPrefix("00010203"))
                    XCTAssertTrue(hex.hasSuffix("fcfdfeff"))
                    XCTAssertEqual(frame["inner"] as? String, hex)
                    XCTAssertEqual(frame["len"] as? Int, 256)
                }
            } catch { XCTFail("Unreadable durable capture: \(error)") }
            saved.fulfill()
        }
        wait(for: [saved], timeout: 30)
        writer.close()
    }

    func testCompactWireCaptureReplaysSplitFramesAndKeepsDurablePrefixAfterTornTail() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact))
        func frame(at unix: UInt32) -> [UInt8] {
            var inner = [UInt8](repeating: 0, count: 112)
            inner[0] = 0x2f
            inner[1] = 18
            inner[2] = 128
            for byte in 0..<4 {
                let value = UInt8(truncatingIfNeeded: unix >> (byte * 8))
                inner[3 + byte] = value
                inner[7 + byte] = value
            }
            inner[14] = 66
            return Gen5Frame.build(inner)
        }
        let time: UInt32 = 1_800_000_000
        let first = frame(at: time)
        writer.chunk(Data(first.prefix(11)), uuid: "history")
        writer.chunk(Data(first.dropFirst(11)), uuid: "history")
        let second = frame(at: time + 1)
        writer.chunk(Data(second), uuid: "history")
        let durable = expectation(description: "Compact file fsynced before ACK")
        writer.flushToDisk { success in
            XCTAssertTrue(success)
            durable.fulfill()
        }
        wait(for: [durable], timeout: 10)
        writer.close()

        let bytes = try Data(contentsOf: writer.url)
        XCTAssertEqual(Data(bytes.prefix(8)), CaptureRecord.fileHeader)
        var torn = bytes
        var third = Data()
        try CaptureRecord.append(.chunk, channel: "history", seconds: 1,
                                 payload: Data(frame(at: time + 2)), to: &third)
        torn.append(contentsOf: third.dropLast(3))
        let partial = directory.appendingPathComponent("interrupted.strapcap")
        try torn.write(to: partial)

        let database = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: directory, database: database, sourceResolver: { _ in "fixture" })
        XCTAssertEqual(audit.partialCaptureFiles, [partial.lastPathComponent])
        XCTAssertEqual(try database.recentSamples().map(\.unix), [Int(time), Int(time + 1)])
        let repeated = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: directory, database: database, sourceResolver: { _ in "fixture" })
        XCTAssertTrue(repeated.completed)
        XCTAssertEqual(try database.recentSamples().count, 2)
    }

    func testCompactWriteBudgetSignalsHighWaterAndSafelyRejectsOverflow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory, queueBudgetBytes: 4096, format: .compact))
        writer.chunk(Data(repeating: 7, count: 3100), uuid: "history")
        XCTAssertGreaterThanOrEqual(writer.pressure.peakBytes, 3072)
        writer.chunk(Data(repeating: 8, count: 5000), uuid: "history")
        XCTAssertTrue(writer.pressure.high)
        XCTAssertFalse(writer.acceptsWrites)
        writer.close()
        let settled = expectation(description: "Rejected burst has no durable ACK")
        writer.flushToDisk { success in
            XCTAssertFalse(success)
            settled.fulfill()
        }
        wait(for: [settled], timeout: 10)
        let bytes = try Data(contentsOf: writer.url)
        var offset = CaptureRecord.fileHeader.count
        guard case let .entry(record) = CaptureRecord.read(bytes, at: &offset) else {
            return XCTFail("Accepted prefix was lost")
        }
        XCTAssertEqual(record.payload, Data(repeating: 7, count: 3100))
        XCTAssertEqual(offset, bytes.endIndex)
    }

    func testHistoryDecoderRejectsOverBudgetNotificationAndPreservesSplitFrameOrder() {
        let decoder = HistoryNotificationDecoder()
        let now = Date()
        XCTAssertFalse(decoder.submit(Data(repeating: 0, count: 2 * 1024 * 1024 + 1), at: now) { _ in
            XCTFail("Unadmitted bytes entered the decoder")
        })
        let first = Gen5Frame.build([0x31, 0x02, 0x01, 0x00])
        let second = Gen5Frame.build([0x31, 0x03, 0x02, 0x00])
        let split = expectation(description: "Partial notification consumed")
        let ready = expectation(description: "Both full frames decoded in order")
        XCTAssertTrue(decoder.submit(Data(first.prefix(10)), at: now) { result in
            XCTAssertTrue(result.frames.isEmpty)
            XCTAssertEqual(result.dropped, 0)
            split.fulfill()
        })
        XCTAssertTrue(decoder.submit(Data(first.dropFirst(10) + second), at: now) { result in
            XCTAssertEqual(result.frames.map(\.bytes), [[0x31, 0x02, 0x01, 0x00], [0x31, 0x03, 0x02, 0x00]])
            XCTAssertEqual(result.dropped, 0)
            ready.fulfill()
        })
        wait(for: [split, ready], timeout: 10, enforceOrder: true)
        XCTAssertFalse(decoder.hasPendingNotifications)
    }

    func testCloseDrainsQueuedRecordsAndRefusesFurtherACK() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory))
        for _ in 0..<100 { writer.chunk(Data([0, 255]), uuid: "test") }
        writer.close()
        let closed = expectation(description: "Closed capture cannot release a trim cursor")
        writer.flushToDisk { success in
            XCTAssertFalse(success)
            do {
                let data = try Data(contentsOf: writer.url)
                XCTAssertEqual(data.split(separator: 0x0A).count, 100)
            } catch { XCTFail("Close lost queued data: \(error)") }
            closed.fulfill()
        }
        wait(for: [closed], timeout: 10)
    }

    func testInterleavedHighRateOpticalIMUAndECGFramesSurviveCheckpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory))
        let types: [UInt8] = [20, 21, 26, 16, 17, 22]
        let cycles = 120
        var expected: [String] = []
        for cycle in 0..<cycles {
            for version in types {
                // Synthetic reassembled historical frames; the capture writer must
                // preserve unknown and known versions equally, without metric routing.
                var bytes = [UInt8](repeating: version, count: version == 21 ? 1232 : 76)
                bytes[0] = 0x2f
                bytes[1] = version
                bytes[2] = UInt8(truncatingIfNeeded: cycle)
                let data = Data(bytes)
                writer.chunk(data, uuid: "history")
                writer.frame(bytes, uuid: "history")
                expected.append(bytes.map { String(format: "%02x", $0) }.joined())
            }
        }
        let checkpoint = expectation(description: "High-rate interleaved raw frames durable before trim")
        writer.flushToDisk { success in
            XCTAssertTrue(success)
            do {
                let lines = try Data(contentsOf: writer.url).split(separator: 0x0a)
                XCTAssertEqual(lines.count, expected.count * 2)
                for index in expected.indices {
                    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[2 * index])) as? [String: Any])
                    let wrapped = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[2 * index + 1])) as? [String: Any])
                    let frame = try XCTUnwrap(wrapped["frame"] as? [String: Any])
                    XCTAssertEqual(raw["chunk"] as? String, expected[index])
                    XCTAssertEqual(frame["inner"] as? String, expected[index])
                }
            } catch {
                XCTFail("Interleaved raw capture was not readable: \(error)")
            }
            checkpoint.fulfill()
        }
        wait(for: [checkpoint], timeout: 30)
        writer.close()
    }

    func testOversizedQueuePayloadFailsClosedWithoutLosingAcceptedPrefix() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory, queueBudgetBytes: 1024))
        writer.chunk(Data([42]), uuid: "history")
        writer.chunk(Data(repeating: 0, count: 2048), uuid: "history")
        XCTAssertFalse(writer.acceptsWrites)
        writer.chunk(Data([43]), uuid: "history")
        writer.close()
        let checkpoint = expectation(description: "Overload never authorizes trim")
        writer.flushToDisk { success in
            XCTAssertFalse(success)
            do {
                let lines = try Data(contentsOf: writer.url).split(separator: 0x0a)
                XCTAssertEqual(lines.count, 1)
                let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0])) as? [String: Any])
                XCTAssertEqual(row["chunk"] as? String, "2a")
            } catch { XCTFail("Accepted prefix not preserved: \(error)") }
            checkpoint.fulfill()
        }
        wait(for: [checkpoint], timeout: 10)
    }

    func testCaptureContinuesAfterCheckpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory))
        writer.chunk(Data([1]), uuid: "test")
        let checkpoint = expectation(description: "Checkpoint preserves open writer")
        writer.flushToDisk { success in
            XCTAssertTrue(success)
            writer.chunk(Data([2]), uuid: "test")
            writer.flushToDisk { success in
                XCTAssertTrue(success)
                do {
                    let data = try Data(contentsOf: writer.url)
                    XCTAssertEqual(data.split(separator: 0x0A).count, 2)
                } catch { XCTFail("Checkpoint lost subsequent records: \(error)") }
                checkpoint.fulfill()
            }
        }
        wait(for: [checkpoint], timeout: 10)
        writer.close()
    }

    func testCheckpointMetadataIsCapturedAtDurableFenceNotAfterLaterWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact))
        writer.chunk(Data([1]), uuid: "test")
        let firstSize = Int64(CaptureRecord.fileHeader.count + 20 + "test".utf8.count + 1)
        let checkpoint = expectation(description: "Durable prefix metadata")
        writer.flushCheckpointToDisk { metadata in
            XCTAssertEqual(metadata?.url, writer.url)
            XCTAssertEqual(metadata?.size, firstSize)
            XCTAssertGreaterThan(metadata?.modified ?? 0, 0)
            checkpoint.fulfill()
        }
        writer.chunk(Data([2]), uuid: "test")
        let second = expectation(description: "Subsequent bytes durable separately")
        writer.flushToDisk { saved in
            XCTAssertTrue(saved)
            XCTAssertEqual((try? Data(contentsOf: writer.url).count), Int(firstSize) + 25)
            second.fulfill()
        }
        wait(for: [checkpoint, second], timeout: 10, enforceOrder: true)
        writer.close()
    }

    func testFailedWriteSyncOrStatNeverPublishesCheckpointOnClose() throws {
        for fault in ["write", "synchronize", "attributes", "malformed attributes"] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            var operations = CaptureWriter.DiskOperations()
            switch fault {
            case "write":
                operations.write = { _, _ in throw CocoaError(.fileWriteUnknown) }
            case "synchronize":
                operations.synchronize = { _ in throw CocoaError(.fileWriteUnknown) }
            case "attributes":
                operations.attributes = { _ in throw CocoaError(.fileReadUnknown) }
            default:
                operations.attributes = { _ in [.size: NSNumber(value: 8)] }
            }
            let writer = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact,
                                                     diskOperations: operations))
            writer.chunk(Data([1]), uuid: "test")
            let rejected = expectation(description: "Failed checkpoint fence: \(fault)")
            writer.flushCheckpointToDisk { metadata in
                XCTAssertNil(metadata, fault)
                rejected.fulfill()
            }
            wait(for: [rejected], timeout: 10)
            // The next flush is a deterministic queue fence after close.
            // Any erroneous success callback must run before this fence.
            writer.close { _, _, _ in XCTFail("False durable checkpoint: \(fault)") }
            let settled = expectation(description: "Close settled: \(fault)")
            writer.flushToDisk { saved in
                XCTAssertFalse(saved, fault)
                settled.fulfill()
            }
            wait(for: [settled], timeout: 10)

            // Independently inject the same failure into the final close itself,
            // without a prior failed flush.
            let closing = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact,
                                                       diskOperations: operations))
            closing.chunk(Data([2]), uuid: "test")
            closing.close { _, _, _ in XCTFail("False final-close checkpoint: \(fault)") }
            let closeFence = expectation(description: "Direct close settled: \(fault)")
            closing.flushToDisk { saved in
                XCTAssertFalse(saved, fault)
                closeFence.fulfill()
            }
            wait(for: [closeFence], timeout: 10)
        }
    }

    func testSuccessfulClosePublishesPositiveDurableMetadata() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact))
        writer.chunk(Data([1]), uuid: "test")
        let closed = expectation(description: "Durable close checkpoint")
        writer.close { url, size, modified in
            XCTAssertEqual(url, writer.url)
            XCTAssertEqual(size, Int64(CaptureRecord.fileHeader.count + 25))
            XCTAssertGreaterThan(modified, 0)
            closed.fulfill()
        }
        wait(for: [closed], timeout: 10)
    }

}

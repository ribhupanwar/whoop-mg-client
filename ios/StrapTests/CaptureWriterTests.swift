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

    func testClosedCaptureLeaseWaitsForActualCloseAndInvalidatesReopenedGeneration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixedDate = Date(timeIntervalSince1970: 1_500_000_000), fixedID = UUID()
        let lock = NSLock(), entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var hold = false
        let operations = CaptureWriter.DiskOperations(write: { handle, data in
            lock.lock(); let shouldHold = hold; lock.unlock()
            if shouldHold {
                entered.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
            }
            try handle.write(contentsOf: data)
        }, filenameDate: { fixedDate }, filenameID: { fixedID })
        var active: CaptureWriter? = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact, diskOperations: operations))
        let url = try XCTUnwrap(active?.url)
        active?.marker("initial")
        let first = expectation(description: "Initial admitted bytes durable")
        active?.flushToDisk { saved in XCTAssertTrue(saved); first.fulfill() }
        wait(for: [first], timeout: 10)
        let initial = try Data(contentsOf: url)
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: url), "A successful flush is not file closure")
        lock.lock(); hold = true; lock.unlock()
        active?.marker("held admitted write")
        XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
        active?.marker("another admitted write")
        let closed = expectation(description: "Actual resource close")
        active?.close { _, _, _ in closed.fulfill() }
        active = nil
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: url), "Nil owner pointer must not certify queued writes")
        XCTAssertEqual(try Data(contentsOf: url), initial)
        XCTAssertNil(CaptureWriter(directory: directory, format: .compact, diskOperations: operations))
        lock.lock(); hold = false; lock.unlock(); release.signal()
        wait(for: [closed], timeout: 10)
        let receipt = try XCTUnwrap(CaptureWriter.closedCaptureReceipt(for: url))
        let final = try Data(contentsOf: url)
        var cursor = CaptureRecord.fileHeader.count, count = 0
        while case .entry = CaptureRecord.read(final, at: &cursor) { count += 1 }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(cursor, final.count)
        var escaped: ClosedCaptureLease?
        try CaptureWriter.withClosedCaptureLease(receipt) { lease in
            escaped = lease
            XCTAssertTrue(lease.isCurrent)
            XCTAssertNil(CaptureWriter(directory: directory, format: .compact, diskOperations: operations))
            XCTAssertNil(CaptureWriter(directory: directory, prefix: "CAPTURE", format: .compact, diskOperations: operations),
                         "Case alias cannot reopen leased bytes")
            XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(receipt) { _ in XCTFail("Overlapping lease") })
            let other = try XCTUnwrap(CaptureWriter(directory: directory, prefix: "unrelated"))
            other.marker("unrelated still admitted")
            let otherClosed = expectation(description: "Unrelated actual close")
            other.close { _, _, _ in otherClosed.fulfill() }
            wait(for: [otherClosed], timeout: 10)
            XCTAssertTrue(lease.isCurrent)
        }
        XCTAssertFalse(try XCTUnwrap(escaped).isCurrent)
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(receipt, cancelled: { true }) { _ in XCTFail("Canceled body") })
        var canceled = false
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(receipt, cancelled: { canceled }) { lease in
            XCTAssertTrue(lease.isCurrent); canceled = true
        }) { XCTAssertTrue($0 is CancellationError) }
        try CaptureWriter.withClosedCaptureLease(receipt) { XCTAssertTrue($0.isCurrent) }
        let reopened = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact, diskOperations: operations))
        XCTAssertEqual(reopened.url, url)
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: url))
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(receipt) { _ in XCTFail("Stale generation") })
        reopened.marker("new generation")
        let reopenedClosed = expectation(description: "New generation actual close")
        reopened.close { _, _, _ in reopenedClosed.fulfill() }
        wait(for: [reopenedClosed], timeout: 10)
        let fresh = try XCTUnwrap(CaptureWriter.closedCaptureReceipt(for: url))
        XCTAssertNotEqual(fresh, receipt)
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(receipt) { _ in XCTFail("Old generation after new close") })
        try CaptureWriter.withClosedCaptureLease(fresh) { XCTAssertTrue($0.isCurrent) }
        let after = try Data(contentsOf: url)
        reopened.marker("cannot be admitted after close")
        XCTAssertEqual(try Data(contentsOf: url), after)
    }

    func testClosedCaptureLeaseRejectsChangedObjectAndLateCancellationMutation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func finished(_ prefix: String) throws -> (CaptureWriter, ClosedCaptureReceipt) {
            let writer = try XCTUnwrap(CaptureWriter(directory: directory, prefix: prefix, format: .compact))
            writer.marker("synthetic")
            let done = expectation(description: "Actual close: " + prefix)
            writer.close { _, _, _ in done.fulfill() }
            wait(for: [done], timeout: 10)
            return (writer, try XCTUnwrap(CaptureWriter.closedCaptureReceipt(for: writer.url)))
        }
        let (changed, changedReceipt) = try finished("changed")
        let original = try Data(contentsOf: changed.url)
        let modified = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: changed.url.path)[.modificationDate] as? Date)
        var replacement = original; replacement[replacement.count - 1] ^= 1
        Thread.sleep(forTimeInterval: 0.02)
        try replacement.write(to: changed.url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: changed.url.path)
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: changed.url))
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(changedReceipt) { _ in XCTFail("Changed same-size file") })
        let (moved, movedReceipt) = try finished("moved")
        let sameBytes = try Data(contentsOf: moved.url)
        try FileManager.default.moveItem(at: moved.url, to: moved.url.appendingPathExtension("original"))
        try sameBytes.write(to: moved.url)
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(movedReceipt) { _ in XCTFail("Same-byte different file") })
        let (linked, linkReceipt) = try finished("linked")
        try FileManager.default.linkItem(at: linked.url, to: linked.url.appendingPathExtension("alias"))
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(linkReceipt) { _ in XCTFail("Hardlink alias") })
        let (late, lateReceipt) = try finished("late")
        let bytes = try Data(contentsOf: late.url)
        var checks = 0
        XCTAssertThrowsError(try CaptureWriter.withClosedCaptureLease(lateReceipt, cancelled: {
            checks += 1
            if checks == 3 {
                Thread.sleep(forTimeInterval: 0.02)
                try! Data(repeating: 0x42, count: bytes.count).write(to: late.url)
            }
            return false
        }) { lease in XCTAssertTrue(lease.isCurrent) })
        XCTAssertEqual(checks, 3)
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: late.url))
        let untracked = directory.appendingPathComponent("historical-untracked.jsonl")
        try Data("evidence".utf8).write(to: untracked)
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: untracked), "No invented receipt for old process files")
    }

    func testClosedCaptureReceiptRequiresActualHandleCloseAndHealthyMetadata() throws {
        for fault in ["write", "sync", "close", "no-op close", "attributes", "overload"] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            var operations = CaptureWriter.DiskOperations()
            switch fault {
            case "write": operations.write = { _, _ in throw CocoaError(.fileWriteUnknown) }
            case "sync": operations.synchronize = { _ in throw CocoaError(.fileWriteUnknown) }
            case "close": operations.close = { _ in throw CocoaError(.fileWriteUnknown) }
            case "no-op close": operations.close = { _ in }
            case "attributes": operations.attributes = { _ in throw CocoaError(.fileReadUnknown) }
            default: break
            }
            let writer = try XCTUnwrap(CaptureWriter(directory: directory,
                queueBudgetBytes: fault == "overload" ? 1 : 16 * 1024 * 1024,
                format: .compact, diskOperations: operations))
            writer.marker("synthetic")
            writer.close()
            let settled = expectation(description: "Actual queue closure settled: " + fault)
            writer.flushToDisk { saved in XCTAssertFalse(saved); settled.fulfill() }
            wait(for: [settled], timeout: 10)
            XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: writer.url), fault)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try XCTUnwrap(CaptureWriter(directory: directory, format: .compact))
        writer.marker("opened object")
        let initial = expectation(description: "Previous open writer prefix durable")
        writer.flushToDisk { saved in XCTAssertTrue(saved); initial.fulfill() }
        wait(for: [initial], timeout: 10)
        let bytes = try Data(contentsOf: writer.url)
        try FileManager.default.moveItem(at: writer.url, to: writer.url.appendingPathExtension("old"))
        try bytes.write(to: writer.url)
        writer.close()
        let settled = expectation(description: "Actual old resource closed after replacement")
        writer.flushToDisk { saved in XCTAssertFalse(saved); settled.fulfill() }
        wait(for: [settled], timeout: 10)
        XCTAssertNil(CaptureWriter.closedCaptureReceipt(for: writer.url), "New path object was not the open writer's object")
    }

}

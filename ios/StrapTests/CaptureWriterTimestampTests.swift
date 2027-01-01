import Foundation
import XCTest
@testable import Strap

final class CaptureWriterTimestampTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func rows(_ writer: CaptureWriter) throws -> [[String: Any]] {
        let saved = expectation(description: "Capture rows are durable before inspection")
        writer.flushToDisk { success in
            XCTAssertTrue(success)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 10)
        return try Data(contentsOf: writer.url).split(separator: 0x0A).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
    }

    private func frameTime(_ row: [String: Any]) throws -> Double {
        let frame = try XCTUnwrap(row["frame"] as? [String: Any])
        return try XCTUnwrap(frame["t"] as? Double)
    }

    private func clockTicks(_ time: Double) -> Double {
        (time * 10_000).rounded()
    }

    private func chunkTime(_ row: [String: Any], recordedAt time: Double,
                           file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        let storedTime = try XCTUnwrap(row["t"] as? Double, file: file, line: line)
        // The writer rounds to 100 microseconds. Foundation's JSON number bridge
        // can change the least-significant bits of a Double on Apple platforms.
        XCTAssertEqual(clockTicks(storedTime), clockTicks(time), file: file, line: line)
        return storedTime
    }

    func testDelayedMirrorKeepsTheNotificationTimestamp() throws {
        let writer = try XCTUnwrap(CaptureWriter(directory: directory()))
        defer { writer.close() }
        let inner: [UInt8] = [0x24, 1, 0x0b, 1]
        let time = writer.chunk(Data(Gen5Frame.build(inner)), uuid: "history")
        Thread.sleep(forTimeInterval: 0.002)
        writer.frame(inner, uuid: "history", notificationTime: time)
        let result = try rows(writer)
        XCTAssertEqual(result.count, 2)
        let storedTime = try chunkTime(result[0], recordedAt: time)
        // Keep the reader's serialized notification/mirror contract exact.
        XCTAssertEqual(try frameTime(result[1]), storedTime)
    }

    func testMultipleFramesKeepOneNotificationTimestamp() throws {
        let writer = try XCTUnwrap(CaptureWriter(directory: directory()))
        defer { writer.close() }
        let first: [UInt8] = [0x24, 1, 0x0b, 1]
        let second: [UInt8] = [0x24, 2, 0x22, 1]
        let time = writer.chunk(Data(Gen5Frame.build(first) + Gen5Frame.build(second)), uuid: "history")
        for inner in [first, second] {
            Thread.sleep(forTimeInterval: 0.002)
            writer.frame(inner, uuid: "history", notificationTime: time)
        }
        let result = try rows(writer)
        XCTAssertEqual(result.count, 3)
        let storedTime = try chunkTime(result[0], recordedAt: time)
        XCTAssertEqual(try frameTime(result[1]), storedTime)
        XCTAssertEqual(try frameTime(result[2]), storedTime)
        let firstRow = try XCTUnwrap(result[1]["frame"] as? [String: Any])
        let secondRow = try XCTUnwrap(result[2]["frame"] as? [String: Any])
        XCTAssertNotEqual(firstRow["inner"] as? String, secondRow["inner"] as? String)
    }

    func testRepeatedIdenticalNotificationsKeepSeparatePairs() throws {
        let writer = try XCTUnwrap(CaptureWriter(directory: directory()))
        defer { writer.close() }
        let inner: [UInt8] = [0x24, 1, 0x0b, 1]
        let data = Data(Gen5Frame.build(inner))
        var times: [Double] = []
        for _ in 0..<2 {
            let time = writer.chunk(data, uuid: "history")
            times.append(time)
            Thread.sleep(forTimeInterval: 0.002)
            writer.frame(inner, uuid: "history", notificationTime: time)
        }
        let result = try rows(writer)
        XCTAssertEqual(result.count, 4)
        XCTAssertNotEqual(times[0], times[1])
        for i in 0..<2 {
            let storedTime = try chunkTime(result[2 * i], recordedAt: times[i])
            XCTAssertEqual(try frameTime(result[2 * i + 1]), storedTime)
        }
    }

    func testTwoWritersUseTheirOwnNotificationClocks() throws {
        let target = try directory()
        let first = try XCTUnwrap(CaptureWriter(directory: target, prefix: "first"))
        defer { first.close() }
        Thread.sleep(forTimeInterval: 0.02)
        let second = try XCTUnwrap(CaptureWriter(directory: target, prefix: "second"))
        defer { second.close() }
        let inner: [UInt8] = [0x24, 1, 0x0b, 1]
        let data = Data(Gen5Frame.build(inner))
        let firstTime = first.chunk(data, uuid: "history")
        let secondTime = second.chunk(data, uuid: "history")
        XCTAssertNotEqual(firstTime, secondTime)
        Thread.sleep(forTimeInterval: 0.002)
        first.frame(inner, uuid: "history", notificationTime: firstTime)
        second.frame(inner, uuid: "history", notificationTime: secondTime)
        let firstRows = try rows(first)
        let secondRows = try rows(second)
        XCTAssertEqual(firstRows.count, 2)
        XCTAssertEqual(secondRows.count, 2)
        let firstStoredTime = try chunkTime(firstRows[0], recordedAt: firstTime)
        let secondStoredTime = try chunkTime(secondRows[0], recordedAt: secondTime)
        XCTAssertEqual(try frameTime(firstRows[1]), firstStoredTime)
        XCTAssertEqual(try frameTime(secondRows[1]), secondStoredTime)
    }

    func testSubMillisecondJSONTimesKeepDistinctClockTicks() throws {
        let writer = try XCTUnwrap(CaptureWriter(directory: directory()))
        defer { writer.close() }
        let inner: [UInt8] = [0x24, 1, 0x0b, 1]
        writer.frame(inner, uuid: "history", notificationTime: 0.0006)
        writer.frame(inner, uuid: "history", notificationTime: 0.0007)
        let result = try rows(writer)
        XCTAssertEqual(result.count, 2)
        let firstTime = try frameTime(result[0])
        let secondTime = try frameTime(result[1])
        XCTAssertEqual(clockTicks(firstTime), 6)
        XCTAssertEqual(clockTicks(secondTime), 7)
        XCTAssertNotEqual(firstTime, secondTime)
        // Exact value observed in the failing Darwin JSON round trip.
        XCTAssertEqual(clockTicks(0.0005999999999999998), 6)
    }
}

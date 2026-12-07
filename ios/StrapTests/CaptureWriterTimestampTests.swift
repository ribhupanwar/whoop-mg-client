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

    func testDelayedMirrorKeepsTheNotificationTimestamp() throws {
        let writer = try XCTUnwrap(CaptureWriter(directory: directory()))
        defer { writer.close() }
        let inner: [UInt8] = [0x24, 1, 0x0b, 1]
        let time = writer.chunk(Data(Gen5Frame.build(inner)), uuid: "history")
        Thread.sleep(forTimeInterval: 0.002)
        writer.frame(inner, uuid: "history", notificationTime: time)
        let result = try rows(writer)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(try XCTUnwrap(result[0]["t"] as? Double), time)
        XCTAssertEqual(try frameTime(result[1]), time)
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
        XCTAssertEqual(try frameTime(result[1]), time)
        XCTAssertEqual(try frameTime(result[2]), time)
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
            XCTAssertEqual(try XCTUnwrap(result[2 * i]["t"] as? Double), times[i])
            XCTAssertEqual(try frameTime(result[2 * i + 1]), times[i])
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
        XCTAssertEqual(try XCTUnwrap(firstRows[0]["t"] as? Double), firstTime)
        XCTAssertEqual(try XCTUnwrap(secondRows[0]["t"] as? Double), secondTime)
        XCTAssertEqual(try frameTime(firstRows[1]), firstTime)
        XCTAssertEqual(try frameTime(secondRows[1]), secondTime)
    }
}

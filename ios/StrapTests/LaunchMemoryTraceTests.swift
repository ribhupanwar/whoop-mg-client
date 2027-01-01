import Foundation
import XCTest
@testable import Strap

final class LaunchMemoryTraceTests: XCTestCase {
    func testCheckpointsArePersistedOnceAndPreviousProcessSurvivesRotation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = directory.appendingPathComponent("current.log")
        let previous = directory.appendingPathComponent("previous.log")
        let first = LaunchMemoryTrace(directory: directory, sample: { 1234 })
        first.record(.appInitBegan)
        first.record(.storeInitBegan)
        first.record(.storeInitBegan)
        let before = try String(contentsOf: current, encoding: .utf8)
        XCTAssertEqual(before.split(separator: "\n").count, 2)
        XCTAssertTrue(before.contains("stage=storeInitBegan footprintBytes=1234"))

        var relayed = ""
        let second = LaunchMemoryTrace(directory: directory, sample: { nil },
                                       reportPrevious: { relayed = $0 })
        second.record(.appInitBegan)
        XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), before)
        XCTAssertTrue(relayed.contains("stage=storeInitBegan"))
        let after = try String(contentsOf: current, encoding: .utf8)
        XCTAssertEqual(after.split(separator: "\n").count, 1)
        XCTAssertTrue(after.contains("footprintBytes=unavailable"))
    }

    func testTraceStaysBoundedAcrossRepeatedForegroundCallbacks() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let trace = LaunchMemoryTrace(directory: directory, sample: { 42 })
        for _ in 0..<1000 {
            trace.record(.foregroundBegan)
            trace.record(.foregroundFinished)
            trace.record(.dailyBackupCheckBegan)
        }
        let bytes = try Data(contentsOf: directory.appendingPathComponent("current.log"))
        XCTAssertLessThan(bytes.count, 8192)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self).split(separator: "\n").count, 3)
    }

    func testUnwritableTraceDoesNotPreventStartup() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try Data([1]).write(to: path)
        let trace = LaunchMemoryTrace(directory: path, sample: { 1 })
        trace.record(.appInitBegan)
        trace.record(.storeInitFinished)
        XCTAssertEqual(try Data(contentsOf: path), Data([1]))
    }
}

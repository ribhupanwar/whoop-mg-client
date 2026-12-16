import Foundation
import XCTest
@testable import Strap

final class TargetedSensorWireCoverageTests: XCTestCase {
    private func inner(_ type: UInt8, _ selector: UInt8, length: Int = 76) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        bytes[0] = type
        bytes[1] = selector
        return bytes
    }

    func testTargetsKeepLayoutAndWriterOutcomeIndependent() {
        var coverage = TargetedSensorWireCoverage()
        for revision: UInt8 in [9, 10, 11, 12, 19, 24, 25, 28] {
            coverage.record(characteristic: "data", inner: inner(47, revision), writerAccepted: true)
            coverage.record(characteristic: "data", inner: inner(47, revision), writerAccepted: false)
            coverage.record(characteristic: "data", inner: inner(43, revision), writerAccepted: true)
            coverage.record(characteristic: "events", inner: inner(47, revision), writerAccepted: false)
            coverage.record(characteristic: "data", inner: inner(47, revision, length: 80), writerAccepted: true)
            XCTAssertEqual(coverage.targets["R\(revision)"]?.observed, 5)
            XCTAssertEqual(coverage.targets["R\(revision)"]?.writerReportedAccepted, 3)
            XCTAssertEqual(coverage.targets["R\(revision)"]?.writerNotReportedAccepted, 2)
        }
        XCTAssertEqual(coverage.layouts.count, 32)
        XCTAssertEqual(coverage.total.observed, 40)
        XCTAssertEqual(coverage.total.writerReportedAccepted, 24)
        XCTAssertEqual(coverage.total.writerNotReportedAccepted, 16)
        XCTAssertEqual(coverage.layouts["R28|data|type=47|len=76"]?.observed, 2)
    }

    func testDedicatedTypesDoNotAssumeSecondarySelectorAndTag8NeedsExactWrapper() {
        var coverage = TargetedSensorWireCoverage()
        for type: UInt8 in [51, 52] {
            for second: UInt8 in [0, 19, 28, 255] {
                coverage.record(characteristic: "data", inner: inner(type, second), writerAccepted: true)
            }
        }
        var tag = inner(47, 22, length: 176)
        tag[13] = 8
        coverage.record(characteristic: "data", inner: tag, writerAccepted: true)
        tag[14] = 1
        coverage.record(characteristic: "data", inner: tag, writerAccepted: false)
        coverage.record(characteristic: "data", inner: Array(tag.dropLast()), writerAccepted: true)
        tag[0] = 43
        coverage.record(characteristic: "data", inner: tag, writerAccepted: true)
        tag[0] = 47; tag[13] = 9
        coverage.record(characteristic: "data", inner: tag, writerAccepted: true)
        coverage.record(characteristic: "data", inner: inner(47, 18), writerAccepted: true)
        coverage.record(characteristic: "command", inner: inner(36, 28), writerAccepted: true)
        coverage.record(characteristic: "data", inner: [47], writerAccepted: true)
        coverage.record(characteristic: "data", inner: [], writerAccepted: true)
        XCTAssertEqual(coverage.parsedFrames, 16)
        XCTAssertEqual(coverage.total.observed, 10)
        XCTAssertEqual(coverage.layouts.count, 4)
        XCTAssertEqual(coverage.targets["Type 51"]?.observed, 4)
        XCTAssertEqual(coverage.targets["Type 52"]?.observed, 4)
        XCTAssertEqual(coverage.targets["R22 tag 8"]?.observed, 2)
        XCTAssertNil(coverage.targets["R28"])
    }

    func testOverflowStillCountsNewTargetsAndKnownLayouts() throws {
        var coverage = TargetedSensorWireCoverage()
        for length in 2..<(2 + TargetedSensorWireCoverage.maxLayouts) {
            coverage.record(characteristic: "data", inner: inner(47, 19, length: length), writerAccepted: true)
        }
        coverage.record(characteristic: "data", inner: inner(47, 28), writerAccepted: false)
        coverage.record(characteristic: "data", inner: inner(47, 19, length: 2), writerAccepted: false)
        XCTAssertEqual(coverage.targets["R28"]?.observed, 1)
        XCTAssertEqual(coverage.targets["R28"]?.writerNotReportedAccepted, 1)
        XCTAssertEqual(coverage.layouts.count, TargetedSensorWireCoverage.maxLayouts)
        XCTAssertEqual(coverage.omittedLayouts.observed, 1)
        XCTAssertEqual(coverage.omittedLayouts.writerNotReportedAccepted, 1)
        XCTAssertEqual(coverage.layouts["R19|data|type=47|len=2"]?.observed, 2)
        XCTAssertEqual(coverage.total.observed, coverage.layouts.values.reduce(0) { $0 + $1.observed } + coverage.omittedLayouts.observed)
        XCTAssertEqual(try JSONDecoder().decode(TargetedSensorWireCoverage.self, from: JSONEncoder().encode(coverage)), coverage)
    }
}

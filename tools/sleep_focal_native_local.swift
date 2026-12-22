import CryptoKit
import Foundation
import XCTest
@testable import Strap

// Only instantiated into an ephemeral local Xcode project. Never add this
// class or its private fixture to hosted CI.
final class SleepFocalPrivateLocalTests: XCTestCase {
    private struct Window: Codable, Equatable {
        let start: Int
        let end: Int
        let wakeEvents: Int
    }
    private struct PublishedWindow: Encodable {
        let start: Int
        let end: Int
        let movementBouts: Int
    }
    private struct Reference: Decodable {
        let snapshotSHA256: String
        let timezoneOffset: Int
        let rowCount: Int
        let canonicalWinnerSHA256: String
        let windows: [Window]
        let gates: [String]
    }
    private struct Receipt: Encodable {
        let firstDivergence: String
        let native: [Window]
        let python: [Window]
        let freshNativePublication: [PublishedWindow]
        let nativeGates: [String]
        let pythonGates: [String]
    }

    private func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testLocalFocalNativeDetector() throws {
        let bundle = Bundle(for: Self.self)
        func resource(_ name: String) throws -> Data {
            try Data(contentsOf: XCTUnwrap(bundle.url(forResource: name, withExtension: "json")))
        }
        let raw = try resource("snapshot")
        let decoder = JSONDecoder()
        let reference = try decoder.decode(Reference.self, from: resource("python-reference"))
        XCTAssertTrue(sha(raw) == reference.snapshotSHA256, "Focal snapshot byte mismatch")
        let rows = try decoder.decode([V18Sample].self, from: raw)
        XCTAssertTrue(!rows.isEmpty && rows.count == reference.rowCount, "Focal row count mismatch")
        let canonical = HistoricalCaptureRecovery.merged(rows).values.sorted { $0.unix < $1.unix }
        let winners = canonical.map { "\($0.unix):\($0.header.recordIndex)\n" }.joined()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: reference.timezoneOffset))
        var gates: [String] = []
        let periods = SleepDetect.detect(rows, calendar: calendar) { event in
            if gates.count < 100, let gate = event["gate"] as? String, let verdict = event["verdict"] as? String {
                gates.append("\(gate):\(verdict)")
            }
        }
        let native = periods.map { Window(start: $0.startUnix, end: $0.endUnix + 1, wakeEvents: $0.wakeEvents) }
        let published = SleepSession.makeAll(samples: rows, periods: periods, overrides: [:], calendar: calendar)
            .map { PublishedWindow(start: $0.startUnix, end: $0.endUnix, movementBouts: $0.movementBouts) }
        let first: String
        if sha(Data(winners.utf8)) != reference.canonicalWinnerSHA256 {
            first = "canonical.selection"
        } else if native.count != reference.windows.count {
            first = "detector.sessionCount"
        } else if let pair = zip(native, reference.windows).enumerated().first(where: { $0.element.0 != $0.element.1 }) {
            let (a, b) = pair.element
            first = "detector.\(pair.offset).\(a.start != b.start ? "onset" : a.end != b.end ? "exclusiveEnd" : "wakeEvents")"
        } else {
            first = "noneThroughDetector"
        }
        let receipt = Receipt(firstDivergence: first, native: native, python: reference.windows,
                              freshNativePublication: published, nativeGates: gates, pythonGates: reference.gates)
        let attachment = XCTAttachment(data: try JSONEncoder().encode(receipt), uniformTypeIdentifier: "public.json")
        attachment.name = "PRIVATE-local-focal-sleep-comparison"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

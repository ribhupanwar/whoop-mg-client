import Foundation
import XCTest
@testable import Strap

final class WhoopComparisonSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }
    private func snapshot(_ extra: String) throws -> WhoopComparisonSnapshot {
        let day = WhoopComparisonSnapshot.dayString(now, calendar: utc)
        return try WhoopComparisonSnapshot.decode(Data(("{\"date\":\"" + day + "\"," + extra + "}").utf8))
    }
    func testValidAndStale() throws {
        let s = try snapshot("\"recovery\":70,\"hrvMs\":42")
        XCTAssertTrue(s.validate(now: now, calendar: utc))
        XCTAssertFalse(s.validate(now: now.addingTimeInterval(86400), calendar: utc))
    }
    func testNightAlignmentRejectsMissingStaleAndFutureSessions() throws {
        let s = try snapshot("\"recovery\":70")
        let today = Int(utc.startOfDay(for: now).timeIntervalSince1970)
        XCTAssertTrue(s.nightIsAligned(endUnixExclusive: Int(now.timeIntervalSince1970), now: now, calendar: utc))
        XCTAssertFalse(s.nightIsAligned(endUnixExclusive: nil, now: now, calendar: utc))
        XCTAssertFalse(s.nightIsAligned(endUnixExclusive: 0, now: now, calendar: utc))
        XCTAssertFalse(s.nightIsAligned(endUnixExclusive: today, now: now, calendar: utc))
        XCTAssertTrue(s.nightIsAligned(endUnixExclusive: today + 1, now: now, calendar: utc))
        XCTAssertFalse(s.nightIsAligned(endUnixExclusive: Int(now.timeIntervalSince1970) + 60, now: now, calendar: utc))
    }
    func testRejectsOutOfRangeAndUnpairedFields() throws {
        XCTAssertFalse(try snapshot("\"recovery\":101").validate(now: now, calendar: utc))
        XCTAssertFalse(try snapshot("\"stress\":1.5").validate(now: now, calendar: utc))
        XCTAssertFalse(try snapshot("\"sleepStart\":\"2027-01-01T01:00:00Z\"").validate(now: now, calendar: utc))
        XCTAssertThrowsError(try WhoopComparisonSnapshot.decode(Data(repeating: 0, count: 128001)))
    }
}

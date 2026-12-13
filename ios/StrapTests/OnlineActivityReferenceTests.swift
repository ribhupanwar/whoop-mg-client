import XCTest
@testable import Strap

final class OnlineActivityReferenceTests: XCTestCase {
    typealias Ref = OnlineActivityReference
    typealias Event = Ref.Event

    func testConfirmationPauseResumeAndEnd() throws {
        var d = Ref()!
        let labels: [String?] = ["running", "running", nil, "running", nil, nil]
        var events: [Event] = []
        for (i, label) in labels.enumerated() {
            events += try d.consume(start: i*500, end: (i+1)*500, label: label)
        }
        XCTAssertEqual(events.map(\.kind), [.confirmed, .paused, .resumed, .paused, .ended])
        XCTAssertEqual(events.map(\.observedAt), [1000, 1500, 2000, 2500, 3000])
        XCTAssertEqual(events.map(\.end), [1000, 1000, 2000, 2000, 2000])
        XCTAssertTrue(events.allSatisfy { $0.start == 0 && $0.label == "running" })
        XCTAssertEqual(events.last?.reason, .pauseLimit)
        XCTAssertTrue(d.finish().isEmpty)
    }

    func testCandidateAndHardBoundaries() throws {
        var d = Ref()!
        XCTAssertTrue(try d.consume(start: 0, end: 500, label: "running").isEmpty)
        XCTAssertTrue(try d.consume(start: 500, end: 1000, label: nil).isEmpty)
        XCTAssertTrue(try d.consume(start: 1000, end: 1500, label: nil).isEmpty)
        XCTAssertTrue(d.finish().isEmpty)
        for (label, valid, reason): (String, Bool, Event.Reason) in [
            ("rest", true, .nonTarget), ("cycling", true, .competing), ("running", false, .invalid)
        ] {
            var d = Ref()!
            _ = try d.consume(start: 0, end: 500, label: "running")
            _ = try d.consume(start: 500, end: 1000, label: "running")
            XCTAssertThrowsError(try d.consume(start: 500, end: 1000, label: "running"))
            XCTAssertEqual(try d.consume(start: 1000, end: 1500, label: label, valid: valid),
                           [Event(kind: .ended, label: "running", start: 0, end: 1000,
                                  observedAt: 1500, reason: reason)])
        }
    }

    func testGapAndOfflineClosure() throws {
        var d = Ref()!
        _ = try d.consume(start: 0, end: 500, label: "cycling")
        _ = try d.consume(start: 500, end: 1000, label: "cycling")
        XCTAssertEqual(try d.consume(start: 2000, end: 2500, label: "cycling").first?.reason, .gap)
        XCTAssertEqual(try d.consume(start: 2500, end: 3000, label: "cycling").first?.kind, .confirmed)
        _ = try d.consume(start: 3000, end: 3500, label: nil)
        XCTAssertEqual(d.finish(), [Event(kind: .ended, label: "cycling", start: 2000, end: 3000,
                                         observedAt: 3500, reason: .streamEnd)])
        XCTAssertTrue(d.finish().isEmpty)
        XCTAssertThrowsError(try d.consume(start: 3500, end: 4000, label: "cycling"))
    }

    func testInvalidPolicyAndCandidateResume() throws {
        XCTAssertNil(Ref(width: 0))
        XCTAssertNil(Ref(minimum: 0))
        XCTAssertNil(Ref(bridge: -1))
        var d = Ref()!
        _ = try d.consume(start: 0, end: 500, label: "running")
        _ = try d.consume(start: 500, end: 1000, label: nil)
        XCTAssertEqual(try d.consume(start: 1000, end: 1500, label: "running").map(\.kind), [.confirmed])
    }
}

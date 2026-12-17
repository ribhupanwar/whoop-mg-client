import XCTest
@testable import Strap

final class StrengthSetReferenceTests: XCTestCase {
    func testSetConfirmationAndRest() throws {
        var s = try XCTUnwrap(StrengthSetReference())
        XCTAssertTrue(try s.consume(start: 0, end: 5, evidence: .exercise("curl", reps: 1)).isEmpty)
        let c = try s.consume(start: 5, end: 10, evidence: .exercise("curl", reps: 2))
        XCTAssertEqual(c.map(\.kind), [.confirmed]); XCTAssertEqual(c.first?.reps, 3)
        XCTAssertEqual(c.first?.observedAt, 10); XCTAssertEqual(c.first?.start, 0)
        let r = try s.consume(start: 10, end: 15, evidence: .rest)
        XCTAssertEqual(r.map(\.kind), [.ended, .restStarted]); XCTAssertEqual(r.first?.end, 10)
        XCTAssertTrue(try s.consume(start: 15, end: 20, evidence: .rest).isEmpty)
        let e = try s.consume(start: 20, end: 25, evidence: .exercise("squat", reps: 1))
        XCTAssertEqual(e.map(\.kind), [.restEnded]); XCTAssertEqual(e.first?.end, 20)
        XCTAssertEqual(e.first?.observedAt, 25)
    }

    func testUnknownAndGapNeverFinishSet() throws {
        for evidence in [StrengthSetReference.Evidence.unknown, .invalid] {
            var s = try XCTUnwrap(StrengthSetReference(minimumWindows: 1))
            _ = try s.consume(start: 0, end: 5, evidence: .exercise("curl", reps: 2))
            let e = try s.consume(start: 5, end: 10, evidence: evidence)
            XCTAssertEqual(e.map(\.kind), [.interrupted]); XCTAssertTrue(s.finish().isEmpty)
        }
        var s = try XCTUnwrap(StrengthSetReference(minimumWindows: 1))
        _ = try s.consume(start: 0, end: 5, evidence: .exercise("curl", reps: 2))
        let e = try s.consume(start: 10, end: 15, evidence: .exercise("curl", reps: 2))
        XCTAssertEqual(e.map(\.kind), [.interrupted, .confirmed])
        XCTAssertEqual(e.first?.reason, .gap); XCTAssertEqual(s.finish().first?.reason, .streamEnd)
        XCTAssertTrue(s.finish().isEmpty)
    }

    func testUnconfirmedAndBadInput() throws {
        var s = try XCTUnwrap(StrengthSetReference())
        _ = try s.consume(start: 0, end: 5, evidence: .exercise("curl", reps: 1))
        XCTAssertThrowsError(try s.consume(start: 0, end: 5, evidence: .rest))
        XCTAssertThrowsError(try s.consume(start: 5, end: 10, evidence: .exercise("curl", reps: -1)))
        XCTAssertTrue(try s.consume(start: 5, end: 10, evidence: .rest).isEmpty)
        XCTAssertTrue(s.finish().isEmpty)
        XCTAssertThrowsError(try s.consume(start: 10, end: 15, evidence: .rest))
    }
}

import XCTest
@testable import Strap

final class StrengthRepetitionReferenceTests: XCTestCase {
    private func policy() throws -> StrengthRepetitionReference.Policy {
        try XCTUnwrap(.init(low: -0.5, high: 0.5, minimum: 4, maximum: 100))
    }

    func testCausalCyclesMatchPythonReference() throws {
        var c = StrengthRepetitionReference(policy: try policy())
        let values: [Double] = [-1, 0, 1, 0, -1, -1, 0, 1, 0, -1, -1]
        let events = try values.enumerated().compactMap { try c.consume(tick: $0.offset, value: $0.element) }
        XCTAssertEqual(events, [.init(start: 0, peak: 2, end: 4), .init(start: 5, peak: 7, end: 9)])
        XCTAssertThrowsError(try c.consume(tick: 10, value: 0))
    }

    func testGapInvalidAndExplicitResetDiscardPartial() throws {
        for mode in 0..<3 {
            var c = StrengthRepetitionReference(policy: try policy())
            _ = try c.consume(tick: 0, value: -1)
            _ = try c.consume(tick: 1, value: 1)
            if mode == 0 { XCTAssertNil(try c.consume(tick: 4, value: -1)) }
            else {
                if mode == 1 { _ = try c.consume(tick: 2, value: .nan) }
                else { c.reset(); _ = try c.consume(tick: 2, value: 0) }
                XCTAssertNil(try c.consume(tick: 3, value: 0))
                XCTAssertNil(try c.consume(tick: 4, value: -1))
            }
        }
    }

    private func block(_ unix: UInt32, index: UInt32, signal: [Double], gyroRate: UInt8 = 100) -> Gen5IMUBuffer {
        Gen5IMUBuffer(version: 21, recordIndex: index, unix: unix, rawSubsecond: 123,
                      accelerationG: [signal, Array(repeating: 0, count: 100), Array(repeating: 0, count: 100)],
                      angularVelocityDPS: Array(repeating: Array(repeating: 0, count: 100), count: 3),
                      rawMetadata: .init(accelPrefix: [1,100,0,100,0,0,0],
                                         gyroPrefix: [gyroRate,0,100,0,0,0,0,0,0,0,0,0]))
    }

    private func shadow() throws -> StrengthR21ShadowReference {
        let p = try XCTUnwrap(StrengthR21ShadowReference.AxisPolicy(
            domain: StrengthR21ShadowReference.domain, axis: 0, polarity: 1, repetition: policy()))
        return try XCTUnwrap(.init(policies: ["curl": p], minimumWindows: 1, minimumReps: 1))
    }

    func testQualifiedR21CrossBlockRepAndRest() throws {
        var s = try shadow()
        var first = Array(repeating: 0.0, count: 100)
        first[95] = -1; first[97] = 1
        var second = Array(repeating: 0.0, count: 100)
        second[2] = -1
        let a = try XCTUnwrap(s.consumeVerifiedBlock(block(1,index: 8,signal: first), wearing: true, evidence: .exercise("curl")))
        XCTAssertTrue(a.repetitions.isEmpty)
        let b = try XCTUnwrap(s.consumeVerifiedBlock(block(2,index: 9,signal: second), wearing: true, evidence: .exercise("curl")))
        XCTAssertEqual(b.repetitions, [.init(start: 195, peak: 197, end: 202)])
        XCTAssertEqual(b.setEvents.map(\.kind), [.confirmed])
        XCTAssertEqual(b.observedAt, 300)
        XCTAssertEqual(b.subsecondQ15, 123)
        XCTAssertNil(try s.consumeVerifiedBlock(block(2,index: 9,signal: second), wearing: true, evidence: .exercise("curl")))
        let r = try XCTUnwrap(s.consumeVerifiedBlock(block(3,index: 10,signal: second), wearing: true, evidence: .rest))
        XCTAssertEqual(r.setEvents.map(\.kind), [.ended, .restStarted])
        XCTAssertEqual(s.finish().map(\.kind), [.restInterrupted])
        XCTAssertTrue(s.finish().isEmpty)
    }

    func testGapUnknownWearAndMetadataCannotBridge() throws {
        for mode in 0..<5 {
            var s = try shadow()
            var a = Array(repeating: 0.0, count: 100)
            a[95] = -1; a[97] = 1
            var b = Array(repeating: 0.0, count: 100); b[2] = -1
            _ = try s.consumeVerifiedBlock(block(1,index: 8,signal: a), wearing: true, evidence: .exercise("curl"))
            let result = try XCTUnwrap(s.consumeVerifiedBlock(
                block(mode == 0 ? 3 : 2,index: mode == 1 ? 99 : 9,signal: b,gyroRate: mode == 2 ? 50 : 100),
                wearing: mode == 3 ? nil : true, evidence: mode == 4 ? .unknown : .exercise("curl")))
            XCTAssertTrue(result.repetitions.isEmpty)
            XCTAssertTrue(result.setEvents.isEmpty)
        }
        XCTAssertNil(StrengthR21ShadowReference.AxisPolicy(domain: "recofit", axis: 0, polarity: 1, repetition: try policy()))
    }
}

import XCTest
@testable import Strap

final class V18OxygenWriterCensusTests: XCTestCase {
    func testAllByteValuesAndUncertainFallback() {
        typealias Evidence = V18OxygenWriterCensus
        var counts: [Evidence.Kind: Int] = [:]
        for raw in 0...255 { counts[Evidence.classify(raw), default: 0] += 1 }
        XCTAssertEqual(counts[.unavailable], 1)
        XCTAssertEqual(counts[.numericCandidate], 30)
        XCTAssertEqual(counts[.ambiguous98], 1)
        XCTAssertEqual(counts[.rangeDiagnostic], 3)
        XCTAssertEqual(counts[.diagnosticMask], 31)
        XCTAssertEqual(counts[.opaque], 190)
        XCTAssertEqual(Evidence.classify(nil), .missing)
        XCTAssertEqual(Evidence.classify(-1), .opaque)
        XCTAssertEqual(Evidence.classify(256), .opaque)
        XCTAssertEqual(Evidence.classify(0xBC), .diagnosticMask)
        XCTAssertEqual(Evidence.classify(0xC0), .opaque)
    }

    func testReplayConflictWearAndMissingCounts() throws {
        typealias Evidence = V18OxygenWriterCensus
        typealias Observation = Evidence.Observation
        let rows = [
            Observation(unix: 1, raw: 98, wearing: true),
            Observation(unix: 1, raw: 98, wearing: true),
            Observation(unix: 2, raw: 93, wearing: true),
            Observation(unix: 3, raw: 98, wearing: true),
            Observation(unix: 3, raw: 97, wearing: true),
            Observation(unix: 4, raw: 98, wearing: false),
            Observation(unix: 5, raw: 0x84, wearing: true),
            Observation(unix: 6, raw: 2, wearing: true),
            Observation(unix: 7, raw: 0, wearing: true),
            Observation(unix: 8, raw: nil, wearing: true),
            Observation(unix: 9, raw: 69, wearing: true),
            Observation(unix: 10, raw: 98, wearing: false),
            Observation(unix: 10, raw: 98, wearing: true),
        ]
        let result = Evidence(observations: rows)
        XCTAssertEqual(result.observedSeconds, 9)
        XCTAssertEqual(result.numericCandidateSeconds, 2)
        XCTAssertEqual(result.ambiguous98Seconds, 1)
        XCTAssertEqual(result.conflictingSeconds, 2)
        XCTAssertEqual(result.rangeDiagnosticSeconds, 1)
        XCTAssertEqual(result.diagnosticMaskSeconds, 1)
        XCTAssertEqual(result.opaqueSeconds, 1)
        XCTAssertEqual(result.unavailableSeconds, 1)
        XCTAssertEqual(result.missingSeconds, 1)
        XCTAssertEqual(Evidence(observations: rows.reversed()), result)
        XCTAssertEqual(try JSONDecoder().decode(Evidence.self, from: JSONEncoder().encode(result)), result)
        XCTAssertTrue(result.diagnosticText.contains("computed/fallback ambiguous"))
    }
}

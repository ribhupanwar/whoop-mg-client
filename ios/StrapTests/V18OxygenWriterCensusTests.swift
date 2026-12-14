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

    func testRawDiagnosticBitsAndLegacyCensus() throws {
        typealias Evidence = V18OxygenWriterCensus
        let rows = (0...255).map { Evidence.Observation(unix: $0, raw: $0, wearing: true) }
        let census = Evidence(observations: rows)
        let flags = try XCTUnwrap(census.diagnosticFlags)
        XCTAssertEqual(census.diagnosticMaskSeconds, 31)
        XCTAssertEqual(census.numericCandidateSeconds, 31)
        XCTAssertEqual(census.ambiguous98Seconds, 1)
        XCTAssertEqual([flags.bit04, flags.bit08, flags.bit10, flags.bit20, flags.bit80],
                       Array(repeating: 16, count: 5))
        XCTAssertEqual(flags.referenceInconsistent0408, 8)
        let replay = Evidence(observations: [
            .init(unix: 1, raw: 0x0C, wearing: true),
            .init(unix: 1, raw: 0x0C, wearing: true),
            .init(unix: 2, raw: 0x84, wearing: true),
            .init(unix: 2, raw: 0x88, wearing: true),
            .init(unix: 3, raw: 0x0C, wearing: false),
            .init(unix: 4, raw: 98, wearing: true),
            .init(unix: 5, raw: 0xC0, wearing: true)
        ])
        XCTAssertEqual(replay.diagnosticMaskSeconds, 1)
        XCTAssertEqual(replay.conflictingSeconds, 1)
        XCTAssertEqual(replay.diagnosticFlags?.referenceInconsistent0408, 1)
        XCTAssertEqual(replay.diagnosticFlags?.bit04, 1)
        XCTAssertEqual(replay.diagnosticFlags?.bit08, 1)
        let encoded = try JSONEncoder().encode(census)
        XCTAssertEqual(try JSONDecoder().decode(Evidence.self, from: encoded), census)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "diagnosticFlags")
        let old = try JSONDecoder().decode(Evidence.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.diagnosticFlags)
        XCTAssertEqual(old.diagnosticMaskSeconds, 31)
        XCTAssertFalse(old.diagnosticText.contains("04+08"))
        XCTAssertTrue(census.diagnosticText.contains("04+08 inconsistent with pinned writer: 8"))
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

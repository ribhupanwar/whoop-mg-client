import XCTest
@testable import Strap

final class V18OxygenWriterPipelineTests: XCTestCase {
    func testAssessmentCountsRawEvidenceWithoutReplacingQualifiedEstimate() throws {
        let start = 1_796_000_000
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 40,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false)

        func sample(_ offset: Int, _ raw: Int, wearing: Bool = true) -> V18Sample {
            let candidate = V18Decoder.spo2Candidate(raw: raw)
            return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(offset + 1), unix: UInt32(start + offset), subsecQ15: 0),
                heartRate: wearing ? 60 : 0, dynamicAccelG: 0.005,
                spo2CandidateRaw: raw, spo2CandidatePct: candidate.pct,
                spo2CandidateKind: candidate.kind, psnrA: 45)
        }

        var rows = (0..<40).map { sample($0, $0 == 5 ? 98 : 93) }
        rows.append(rows[5])
        rows.append(sample(40, 98))
        let expected = OxygenHighSignalEvidence.calculate(rows.filter { $0.unix < start + 40 })
        let assessment = OxygenPipelineAssessment.assess(day: nil, session: session, samples: rows)
        XCTAssertEqual(assessment.v18CandidatePct, expected.candidateMedian)
        XCTAssertEqual(assessment.v18QualifiedSeconds, expected.acceptedWindowSeconds)
        XCTAssertFalse(assessment.wavelengthMappingVerified)
        let census = try XCTUnwrap(assessment.writerCensus)
        XCTAssertEqual(census.numericCandidateSeconds, 40)
        XCTAssertEqual(census.ambiguous98Seconds, 1)
        XCTAssertTrue(assessment.blocker.contains("computed/fallback ambiguous"))

        let encoded = try JSONEncoder().encode(assessment)
        XCTAssertEqual(try JSONDecoder().decode(OxygenPipelineAssessment.self, from: encoded), assessment)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "writerCensus")
        let decoded = try JSONDecoder().decode(OxygenPipelineAssessment.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.writerCensus)
        XCTAssertEqual(decoded.v18CandidatePct, assessment.v18CandidatePct)
    }
}

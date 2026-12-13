import Foundation
import XCTest
@testable import Strap

final class TargetedSensorWireCoverageIntegrationTests: XCTestCase {
    func testParsedInnerPathTracksTargetsWithoutClaimingDecoderSuccess() throws {
        var diagnostics = RawPipelineDiagnostics()
        XCTAssertNil(diagnostics.targetedWireCoverage)
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: [47, 18], wroteJSONL: true)
        XCTAssertEqual(diagnostics.targetedWireCoverage?.parsedFrames, 1)
        XCTAssertEqual(diagnostics.targetedWireCoverage?.total.observed, 0)
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: [47, 28, 1, 2], wroteJSONL: false)
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: [47, 28, 1, 2], wroteJSONL: true)
        diagnostics.recordRejected("v28_undecodable")
        let coverage = try XCTUnwrap(diagnostics.targetedWireCoverage)
        XCTAssertEqual(coverage.total.observed, 2)
        XCTAssertEqual(coverage.total.writerReportedAccepted, 1)
        XCTAssertEqual(coverage.total.writerNotReportedAccepted, 1)
        XCTAssertEqual(diagnostics.parsedHistoricalVersionCounts[28], 2)
        XCTAssertEqual(diagnostics.jsonlWrittenFrames, 2)
        XCTAssertEqual(diagnostics.jsonlSkippedFrames, 1)
        XCTAssertEqual(diagnostics.rejectedByRoute["v28_undecodable"], 1)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self, from: JSONEncoder().encode(diagnostics)), diagnostics)

        // Older exported diagnostics omit the newly added optional section.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(diagnostics)) as? [String: Any])
        old.removeValue(forKey: "targetedWireCoverage")
        let legacy = try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.targetedWireCoverage)
        XCTAssertEqual(legacy.jsonlWrittenFrames, 2)
    }
}

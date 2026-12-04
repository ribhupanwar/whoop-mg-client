import Foundation
import XCTest
@testable import Strap

final class VitalAccuracyV3Tests: XCTestCase {
    private let start = 1_800_000_000
    private func rows(flat: Bool = false) -> [V18Sample] {
        (0..<60).map { i in
            let rr = flat ? 1000 : Int(1000 + 40 * sin(2 * Double.pi * 0.25 * Double(i)))
            return V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                recordIndex: UInt32(start + i), unix: UInt32(start + i), subsecQ15: 0),
                heartRate: 60, rrIntervalsMS: [rr], dynamicAccelG: 0.01, sleepState: 2)
        }
    }

    func testShortRSASyntheticAndMissingData() throws {
        let full = rows()
        let result = VitalAccuracyV3.window(full, start: start, end: start + 60)
        XCTAssertEqual(try XCTUnwrap(result.rpm), 15, accuracy: 1)
        XCTAssertNil(VitalAccuracyV3.window(rows(flat: true), start: start, end: start + 60).rpm)
        XCTAssertNil(VitalAccuracyV3.window(Array(full.prefix(20)), start: start, end: start + 60).rpm)
        XCTAssertNil(VitalAccuracyV3.window(full.filter { $0.unix % 5 != 0 }, start: start, end: start + 60).rpm)
    }

    func testConsensusCountsMissingAttempts() {
        XCTAssertNil(VitalAccuracyV3.consensus([18, 18, 18], attempts: 10, minimum: 3, fraction: 0.5).1)
        XCTAssertEqual(VitalAccuracyV3.consensus([18, 18, 19, 18, 18], attempts: 8, minimum: 5, fraction: 0.5).1, 18)
        XCTAssertNil(VitalAccuracyV3.consensus([12, 18, 24], attempts: 3, minimum: 3, fraction: 0.5).1)
    }

    func testOpticalMorphologyRefusesFlatAndShortWaveform() throws {
        XCTAssertNil(V26PulseMorphologySummary.measure(Array(repeating: 1, count: 1000)))
        XCTAssertNil(V26PulseMorphologySummary.measure(Array(repeating: 1, count: 25)))
        let signal = (0..<1000).map { 1000 + 100 * sin(2 * Double.pi * Double($0) / 25) }
        let shape = try XCTUnwrap(V26PulseMorphologySummary.measure(signal))
        XCTAssertGreaterThan(shape.pulseCount, 20)
        XCTAssertGreaterThan(shape.medianRiseSlopeADCPerSecond, 0)
        XCTAssertGreaterThan(shape.medianHalfWidthSeconds, 0)
    }
}


extension VitalAccuracyV3Tests {
    private func hrvFixture(_ offset: Int, value: Double = 50,
                            quiet: Int = 240) -> RecoveryDiagnostics.HRVWindowEvidence {
        RecoveryDiagnostics.HRVWindowEvidence(startUnix: start + offset,
            endUnixExclusive: start + offset + 300, observedSeconds: 300,
            eligibleQuietSeconds: quiet, bandState2Seconds: 200, bandState3Seconds: 100,
            estimatedDeepSeconds: 100, estimatedWakeSeconds: 0, rawBeats: 300,
            cleanBeats: 250, rrDurationSeconds: 240, rrDurationCoverage: 0.8,
            candidateRMSSD: value, productionBucketGate: "qualifies_primary_bucket")
    }

    func testHRVReplayAndOutOfNightEvidenceCannotCreateConsensus() {
        let repeated = hrvFixture(0)
        let report = VitalAccuracyV3.hrv([repeated, repeated, repeated, hrvFixture(-300),
            hrvFixture(900)], start: start, end: start + 900, stageComplete: true)
        XCTAssertEqual(report.qualifyingWindows, 1)
        XCTAssertNil(report.medianRMSSD)
        XCTAssertNil(report.stageLateQualityRMSSD)
    }

    func testHRVIndependentWindowsAndQuietCoverage() {
        let report = VitalAccuracyV3.hrv([hrvFixture(0, value: 45),
            hrvFixture(150, value: 200), hrvFixture(300, value: 50),
            hrvFixture(600, value: 55), hrvFixture(900, quiet: 100)],
            start: start, end: start + 1200, stageComplete: false)
        XCTAssertEqual(report.qualifyingWindows, 3)
        XCTAssertEqual(report.medianRMSSD, 50)
        XCTAssertNil(report.stageLateQualityRMSSD)
    }

    func testBridgeRejectsUnsafeEndpointAndCredentials() throws {
        for raw in ["http://example.test", "https://user:pass@example.test",
                    "https://example.test?token=bad", "https://example.test#fragment"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(try ResearchBridgeSender(endpoint: url, token: "valid", deviceID: "test"))
        }
        let url = try XCTUnwrap(URL(string: "https://example.test"))
        XCTAssertThrowsError(try ResearchBridgeSender(endpoint: url, token: "", deviceID: "test"))
        XCTAssertThrowsError(try ResearchBridgeSender(endpoint: url, token: "bad\nheader", deviceID: "test"))
    }

    func testBridgeRejectsOversizedBatchBeforeNetwork() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.test"))
        let sender = try ResearchBridgeSender(endpoint: url, token: "valid", deviceID: "test")
        let event = ResearchBridgeSender.Event(timestamp_ms: 0, type: "bridge_probe",
                                               heart_rate_bpm: nil, rr_intervals_ms: nil)
        do {
            _ = try await sender.send(Array(repeating: event, count: 257))
            XCTFail("oversized batch accepted")
        } catch ResearchBridgeSender.BridgeError.batchTooLarge {
            // Expected before networking.
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}

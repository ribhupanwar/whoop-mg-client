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


extension VitalAccuracyV3Tests {
    func testPhase5SlowHRRetainsObservedEmptySeconds() throws {
        // Synthetic 50-bpm train with a respiratory modulation at 15 rpm.
        // Empty rows describe still, observed seconds, not missing packets.
        var beats: [Int: [Int]] = [:]
        var t = 0.0
        while t < 720 {
            let rr = Int(1200 + 65 * sin(2 * Double.pi * 0.25 * t))
            t += Double(rr) / 1000
            if t < 720 { beats[Int(t), default: []].append(rr) }
        }
        let full = (0..<720).map { i in
            V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                recordIndex: UInt32(start + i), unix: UInt32(start + i), subsecQ15: 0),
                heartRate: 50, rrIntervalsMS: beats[i] ?? [], dynamicAccelG: 0.01, sleepState: 2)
        }
        XCTAssertTrue(full.contains { $0.rrIntervalsMS.isEmpty })
        let result = RespirationV4Evidence.evaluate(full, start: start, end: start + 720)
        XCTAssertEqual(try XCTUnwrap(result.candidateRPM), 15, accuracy: 1.0)
        XCTAssertEqual(result.attemptedWindows, 6)
        XCTAssertEqual(RespirationV4Evidence.evaluate(full + full, start: start, end: start + 720), result)
        XCTAssertNil(RespirationV4Evidence.evaluate(full.filter { $0.unix % 120 != 30 },
            start: start, end: start + 720).candidateRPM)
    }

    func testPhase5OxygenQualityRejectsMissingMotionAndReplay() {
        func sample(_ i: Int, _ pct: Int, _ motion: Double?, _ psnr: Int?) -> V18Sample {
            V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                recordIndex: UInt32(start + i), unix: UInt32(start + i), subsecQ15: 0),
                heartRate: 60, dynamicAccelG: motion, spo2CandidateRaw: pct,
                spo2CandidatePct: pct, spo2CandidateKind: .pct, psnrA: psnr)
        }
        let valid = (0..<5).map { sample($0, 94, 0.01, 40) }
        let mixed = valid + valid + [sample(6, 99, nil, 40), sample(7, 99, 0.01, nil),
            sample(8, 99, 0.05, 40), sample(9, 99, 0.01, -128),
            sample(10, 99, 0.01, 34), sample(11, -1, 0.01, 40)]
        let result = OxygenHighSignalEvidence.calculate(mixed)
        XCTAssertEqual(result.acceptedSeconds, 5)
        XCTAssertEqual(result.candidateMean, 94)
        XCTAssertNil(OxygenHighSignalEvidence.calculate(mixed + [sample(0, 99, 0.01, 40)]).candidateMean)
    }
}

extension VitalAccuracyV3Tests {
    func testPhase5CycleCorroborationAndWrongFrequency() throws {
        let signal = (0..<480).map { 60 * sin(2 * Double.pi * 0.25 * Double($0) / 4) }
        let value = try XCTUnwrap(RespirationV4Evidence.cycleEvidence(signal, spectralRPM: 15))
        XCTAssertLessThan(value, 10)
        XCTAssertNil(RespirationV4Evidence.cycleEvidence(signal, spectralRPM: 24))
        XCTAssertNil(RespirationV4Evidence.cycleEvidence(Array(repeating: 1000, count: 480), spectralRPM: 15))
    }
}

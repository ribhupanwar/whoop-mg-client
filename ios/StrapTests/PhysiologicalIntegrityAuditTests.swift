import Foundation
import XCTest
@testable import Strap

/// End-to-end physiological integrity audit regression tests.
///
/// Confirmed defects are encoded as STRICT expected failures. The suite stays green while the
/// defect exists, and reports an unexpected success as soon as the defect is fixed, which forces
/// the marker to be removed. Characterization tests pin behaviour that is intentional or documented,
/// so any change to it is a deliberate decision. Production code is not modified here.
final class PhysiologicalIntegrityAuditTests: XCTestCase {
    private let start = 1_800_000_000
    private let baseline = Baseline(lnRMSSDMean: 4.0, lnRMSSDSD: 0.2, rhrMean: 55, rhrSD: 3, days: 14)

    private func strictExpectedFailure(_ message: String, _ body: () -> Void) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = true
        XCTExpectFailure(message, options: options, failingBlock: body)
    }

    private func makeSample(_ index: Int, rr: [Int]) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 128,
                recordIndex: UInt32(start + index),
                unix: UInt32(start + index),
                subsecQ15: 0
            ),
            heartRate: 60,
            rrIntervalsMS: rr,
            dynamicAccelG: 0.01,
            sleepState: 2,
            rrPaddingValid: true
        )
    }

    /// One beat per second on a repeating 970, 1000, 1030 ms pattern. Worn and quiet throughout.
    private func steadyQuietSamples(seconds: Int) -> [V18Sample] {
        (0..<seconds).map { index -> V18Sample in
            makeSample(index, rr: [1000 + ((index % 3) - 1) * 30])
        }
    }

    // MARK: - HRV scaling (passes: formulas match hand computation)

    /// RMSSD = sqrt(mean of squared successive differences) = sqrt((20^2 + 40^2) / 2) = sqrt(1000).
    /// SDNN = sample standard deviation = 20 ms. pNN50 counts differences above 50 ms, so it is 0.
    func testRMSSDSDNNAndPNN50MatchHandComputation() throws {
        let nn = [800.0, 820.0, 780.0]
        XCTAssertEqual(try XCTUnwrap(Hrv.rmssd(nn)), 1000.0.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Hrv.sdnn(nn)), 20.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Hrv.pnn50(nn)), 0.0, accuracy: 1e-9)
    }

    // MARK: - Recovery

    func testLogisticOriginIsFiftyPoints() {
        XCTAssertEqual(Recovery.logistic(0), 50.0, accuracy: 1e-12)
    }

    /// Defect R-1. Identical HRV and RHR at baseline give 62 with 90% sleep performance and 50 with
    /// no sleep measurement. Renormalizing over the remaining weights pulls a missing-sleep day toward
    /// the neutral 50, so an absent sleep measurement lowers recovery for identical physiology.
    func testDefect_R1_MissingSleepLowersScoreForIdenticalPhysiology() {
        let withSleep = Recovery.score(
            lnRMSSD: 4.0, rhr: 55, sleepHours: nil, sleepNeedHours: nil,
            baseline: baseline, sleepPerformance: 90
        )
        let withoutSleep = Recovery.score(
            lnRMSSD: 4.0, rhr: 55, sleepHours: nil, sleepNeedHours: nil,
            baseline: baseline
        )
        strictExpectedFailure("R-1: missing sleep renormalizes weights and changes the score") {
            XCTAssertEqual(withoutSleep.score ?? -1, withSleep.score ?? -1, accuracy: 0.5)
        }
    }

    /// Defect R-2. The respiratory illness penalty is zero at 1.15 rpm above baseline and 2.5% at
    /// 1.25 rpm. A 0.1 rpm change therefore moves the score by about 1.5 points. The penalty should be
    /// continuous at its threshold.
    func testDefect_R2_RespiratoryPenaltyStepsAtThreshold() {
        let below = Recovery.score(
            lnRMSSD: 4.0, rhr: 55, sleepHours: nil, sleepNeedHours: nil, baseline: baseline,
            respiratoryRate: 15.15, respiratoryRateBaseline: 14, sleepPerformance: 90
        )
        let above = Recovery.score(
            lnRMSSD: 4.0, rhr: 55, sleepHours: nil, sleepNeedHours: nil, baseline: baseline,
            respiratoryRate: 15.25, respiratoryRateBaseline: 14, sleepPerformance: 90
        )
        strictExpectedFailure("R-2: respiratory penalty steps from zero to 2.5 percent at the 1.2 rpm threshold") {
            XCTAssertEqual(below.score ?? -1, above.score ?? -1, accuracy: 0.5)
        }
    }

    /// Passes. The nocturnal-stress penalty starts at zero exactly at its threshold, so it is continuous.
    /// This contrasts with the respiratory penalty in R-2.
    func testNocturnalStressPenaltyIsContinuousAtThreshold() {
        let at = Recovery.score(
            lnRMSSD: 4.0, rhr: 55, sleepHours: nil, sleepNeedHours: nil, baseline: baseline,
            sleepPerformance: 90, nocturnalStress: 1.5
        )
        let just = Recovery.score(
            lnRMSSD: 4.0, rhr: 55, sleepHours: nil, sleepNeedHours: nil, baseline: baseline,
            sleepPerformance: 90, nocturnalStress: 1.5001
        )
        XCTAssertEqual(at.score ?? -1, just.score ?? -1, accuracy: 0.2)
    }

    // MARK: - HRV nightly window selection (characterization)

    /// Characterization of finding H-1. Deep-sleep epochs are used only when no five-minute window
    /// qualifies. When windows qualify, the nightly estimate is the mean over all qualifying windows,
    /// so supplying deep epochs changes nothing. swsRestingHRV documents SWS as the preferred window.
    /// This test pins the current behaviour so any change to it is deliberate.
    func testCharacterization_H1_WindowedHRVIgnoresDeepEpochsWhenWindowsQualify() throws {
        let samples = steadyQuietSamples(seconds: 600)
        let plain = Hrv.windowedSleepHRV(samples)
        let deep = Hrv.windowedSleepHRV(samples, deepEpochs: [start...(start + 599)])
        XCTAssertEqual(plain.qualifyingWindows, 2)
        XCTAssertFalse(deep.usedSWSFallback)
        let plainRMSSD = try XCTUnwrap(plain.result.rmssdMS)
        let deepRMSSD = try XCTUnwrap(deep.result.rmssdMS)
        XCTAssertEqual(plainRMSSD, deepRMSSD, accuracy: 1e-12)
    }

    // MARK: - Daily metric persistence (characterization)

    /// Characterization of finding DATA-2. When today's recomputation yields no awake HRV or RHR, the
    /// prior values are retained without any coverage or provenance check. That protects against a
    /// partial sync, but a persisted value cannot be shown to come from the current capture.
    func testCharacterization_DATA2_MergeDayRetainsPriorAwakeValueWhenFreshIsNil() {
        let previous = DayMetrics(
            dateKey: "2026-12-01", state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: nil, steps: nil, awakeLnRMSSD: 4.0, awakeRestingHR: 55
        )
        let fresh = DayMetrics(
            dateKey: "2026-12-01", state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: nil, steps: nil
        )
        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(merged.awakeLnRMSSD, 4.0)
        XCTAssertEqual(merged.awakeRestingHR, 55)
    }
}

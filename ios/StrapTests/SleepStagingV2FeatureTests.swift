import Foundation
import XCTest
@testable import Strap

/// Synthetic engineering tests for the V2 RR-quality features (SDNN, NN coverage),
/// the quiescence-gated RMSSD term, personal-baseline construction and multi-night
/// aggregation. They establish plumbing, invariants and determinism. They do NOT
/// establish physiological accuracy; real-night validation is a separate gate.
final class SleepStagingV2FeatureTests: XCTestCase {
    private struct Rng {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    private struct Block {
        var minutes: Int
        var hr: Double
        var amplitude: Double
        var moveProbability = 0.0
        var state: Int? = 2
    }

    private let start = 1_800_000_000

    private func row(_ unix: Int, hr: Int, rr: [Int], accel: Double,
                     gravity: (Double, Double, Double), state: Int?) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(truncatingIfNeeded: unix),
            unix: UInt32(truncatingIfNeeded: unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: accel,
            gravityXG: gravity.0, gravityYG: gravity.1, gravityZG: gravity.2,
            sleepState: state)
    }

    private func night(_ blocks: [Block], seed: UInt64 = 11) -> (samples: [V18Sample], period: SleepPeriod) {
        var rng = Rng(state: seed)
        var samples: [V18Sample] = []
        var unix = start
        for block in blocks {
            for second in 0..<(block.minutes * 60) {
                let wave = sin(2 * Double.pi * Double(second) / 47.0)
                let noise = (rng.next() - 0.5) * block.amplitude
                let hr = max(36, min(200, Int((block.hr + block.amplitude * wave + noise).rounded())))
                let moving = rng.next() < block.moveProbability
                let gravity = moving
                    ? (rng.next() * 2 - 1, rng.next() * 2 - 1, rng.next() * 2 - 1)
                    : (0.0, 0.0, 1.0)
                let beat = Int((60000.0 / Double(hr) + (rng.next() - 0.5) * block.amplitude * 6).rounded())
                samples.append(row(unix, hr: hr, rr: [beat], accel: moving ? 0.3 : 0.01,
                                   gravity: gravity, state: block.state))
                unix += 1
            }
        }
        let period = SleepPeriod(startUnix: start, endUnix: unix - 1, quietFraction: 0.9,
                                 meanHR: 58, wakeEvents: 0)
        return (samples, period)
    }

    private var standardNight: [Block] {
        [Block(minutes: 10, hr: 70, amplitude: 6, moveProbability: 0.25),
         Block(minutes: 30, hr: 60, amplitude: 3),
         Block(minutes: 40, hr: 52, amplitude: 0.8),
         Block(minutes: 30, hr: 58, amplitude: 3),
         Block(minutes: 30, hr: 62, amplitude: 6),
         Block(minutes: 40, hr: 57, amplitude: 2.5),
         Block(minutes: 20, hr: 52, amplitude: 0.8),
         Block(minutes: 40, hr: 62, amplitude: 6),
         Block(minutes: 20, hr: 58, amplitude: 3)]
    }

    private func traced(_ data: (samples: [V18Sample], period: SleepPeriod), _ v2: SleepStager.V2Options?)
        -> (SleepStaging, [SleepStager.StageDecisionEvidence]) {
        var trace: [SleepStager.StageDecisionEvidence] = []
        let staging = SleepStager.stage(samples: data.samples, period: data.period,
                                        decisionSink: { trace = $0 }, v2: v2)
        return (staging, trace)
    }

    private func alternating(_ count: Int, outlierAt: Int? = nil) -> [(t: Double, rr: Double)] {
        var beats: [(t: Double, rr: Double)] = []
        for index in 0..<count {
            let normal: Double = index % 2 == 0 ? 990.0 : 1010.0
            let rr: Double = outlierAt == index ? 1900.0 : normal
            beats.append((t: Double(index), rr: rr))
        }
        return beats
    }

    // MARK: - SDNN and NN coverage

    func testNNCoverageAndSDNNKnownValues() throws {
        let clean = alternating(40)
        let full = SleepStager.rrQuality(clean, expectedBeats: 40)
        XCTAssertEqual(full.nnBeats, 40)
        XCTAssertEqual(try XCTUnwrap(full.nnCoverage), 1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(full.sdnn), (4000.0 / 39.0).squareRoot(), accuracy: 1e-9)
        let half = SleepStager.rrQuality(clean, expectedBeats: 80)
        XCTAssertEqual(try XCTUnwrap(half.nnCoverage), 0.5, accuracy: 1e-9)
        // Keep the existing gate clamped but expose over-delivery separately.
        let excess = SleepStager.rrQuality(clean, expectedBeats: 10)
        XCTAssertEqual(try XCTUnwrap(excess.nnCoverage), 1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(excess.nnCoverageRaw), 4, accuracy: 1e-9)
        XCTAssertEqual(excess.nnOverDelivery, true)
        XCTAssertEqual(half.nnOverDelivery, false)
        XCTAssertNil(SleepStager.rrQuality(clean).nnCoverageRaw)
        XCTAssertNil(SleepStager.rrQuality(clean).nnOverDelivery)
        XCTAssertNil(SleepStager.rrQuality(clean).nnCoverage)
        // No delivered beats while HR implies some: coverage is 0, not unknown.
        XCTAssertEqual(try XCTUnwrap(SleepStager.rrQuality([], expectedBeats: 10).nnCoverage), 0, accuracy: 1e-9)
        // SDNN is withheld below the clean-beat minimum, never estimated.
        XCTAssertNil(SleepStager.rrQuality(Array(clean.prefix(10)), expectedBeats: 10).sdnn)
    }

    func testSDNNAndNNCountExcludeArtifactBeats() throws {
        let quality = SleepStager.rrQuality(alternating(41, outlierAt: 20), expectedBeats: 41)
        XCTAssertEqual(quality.nnBeats, 40)
        XCTAssertEqual(quality.pairs, 38)
        XCTAssertEqual(try XCTUnwrap(quality.artifactFraction), 1.0 / 41.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(quality.nnCoverage), 40.0 / 41.0, accuracy: 1e-9)
        // The 1900 ms artifact must not inflate SDNN.
        XCTAssertEqual(try XCTUnwrap(quality.sdnn), 10.0, accuracy: 0.5)
    }

    // MARK: - Quiescence- and coverage-gated RMSSD Deep term

    func testGatedRMSSDScoresOnlyQuiescentCoveredEpochsAndUngatedDoesNot() {
        let data = night(standardNight)
        let gated = traced(data, .candidate)
        var ungatedOptions = SleepStager.V2Options()
        ungatedOptions.rmssdDeepWeight = 0.3
        let ungated = traced(data, ungatedOptions)

        var scored = 0
        for item in gated.1 where item.v2DeepRMSSDTerm != 0 {
            scored += 1
            XCTAssertEqual(item.moveFrac ?? 0, 0)
            XCTAssertEqual(item.dynamicMotionFraction ?? 0, 0)
            XCTAssertGreaterThanOrEqual(item.nnCoverage ?? 0, 0.5)
        }
        XCTAssertGreaterThan(scored, 0)
        XCTAssertTrue(gated.1.filter { ($0.moveFrac ?? 0) > 0 }.allSatisfy { $0.v2DeepRMSSDTerm == 0 })
        // The ungated ablation does score moving epochs: that is the gate's effect.
        XCTAssertTrue(ungated.1.contains { ($0.moveFrac ?? 0) > 0 && $0.v2DeepRMSSDTerm != 0 })
    }

    func testNNCoverageGateWithholdsRMSSDWhenCoverageImpossible() {
        let data = night(standardNight)
        var options = SleepStager.V2Options()
        options.rmssdDeepWeight = 0.3
        // Coverage is clamped to 1, so a gate above 1 can never pass.
        options.minNNCoverage = 1.5
        let traces = traced(data, options)
        XCTAssertFalse(traces.1.isEmpty)
        XCTAssertTrue(traces.1.allSatisfy { $0.v2DeepRMSSDTerm == 0 })
        XCTAssertTrue(traces.1.allSatisfy { $0.missingFeatures.contains("rmssd_qualified") })
    }

    func testTraceCarriesSDNNAndNNCoverageOnlyWhenV2IsEnabled() {
        let data = night(standardNight)
        let v1 = traced(data, nil)
        XCTAssertTrue(v1.1.allSatisfy { $0.sdnn == nil && $0.nnCoverage == nil && $0.nnBeats == 0 })
        let v2 = traced(data, .candidate)
        XCTAssertTrue(v2.1.contains { $0.sdnn != nil })
        XCTAssertTrue(v2.1.contains { ($0.nnCoverage ?? 0) > 0 })
    }

    func testAblationListIncludesGatedRMSSDAndDefaultsStillEqualV1() {
        let names = SleepStager.V2Options.ablations.map(\.name)
        XCTAssertEqual(names.first, "v2_defaults_equal_v1")
        XCTAssertTrue(names.contains("rmssd_deep_0_3_gated"))
        let coverageOnly = SleepStager.V2Options.ablations.first { $0.name == "rmssd_deep_0_3_coverage_only" }?.options
        let quietOnly = SleepStager.V2Options.ablations.first { $0.name == "rmssd_deep_0_3_quiescence_only" }?.options
        XCTAssertEqual(coverageOnly?.minNNCoverage, 0.5)
        XCTAssertEqual(coverageOnly?.rmssdRequiresQuiescence, false)
        XCTAssertEqual(quietOnly?.minNNCoverage, 0)
        XCTAssertEqual(quietOnly?.rmssdRequiresQuiescence, true)
        XCTAssertEqual(SleepStager.V2Options.ablations.first?.options, SleepStager.V2Options())
        XCTAssertEqual(SleepStager.V2Options().minNNCoverage, 0)
        XCTAssertFalse(SleepStager.V2Options().rmssdRequiresQuiescence)
        XCTAssertTrue(SleepStager.V2Options.candidate.rmssdRequiresQuiescence)
        let data = night(standardNight)
        XCTAssertEqual(SleepStager.stage(samples: data.samples, period: data.period),
                       SleepStager.stage(samples: data.samples, period: data.period,
                                         decisionSink: nil, v2: SleepStager.V2Options()))
    }

    // MARK: - Personal baseline

    private func summary(_ median: Double, _ mad: Double = 3, epochs: Int = 500) -> SleepStager.NightHRSummary {
        SleepStager.NightHRSummary(medianHR: median, madHR: mad, validEpochs: epochs)
    }

    func testNightHRSummaryFromTraceAndMinimumEpochs() throws {
        let data = night(standardNight)
        let trace = traced(data, nil).1
        let result = try XCTUnwrap(SleepStager.nightHRSummary(trace: trace))
        XCTAssertEqual(result.validEpochs, trace.compactMap(\.hr).count)
        XCTAssertGreaterThan(result.medianHR, 50)
        XCTAssertLessThan(result.medianHR, 72)
        XCTAssertGreaterThan(result.madHR, 0)
        XCTAssertNil(SleepStager.nightHRSummary(trace: Array(trace.prefix(50))))
        XCTAssertNil(SleepStager.nightHRSummary(trace: []))
    }

    func testPersonalBaselineNeedsFiveUsableNightsAndIsRobust() throws {
        let four = [50.0, 52, 54, 56].map { summary($0) }
        XCTAssertNil(SleepStager.personalBaseline(from: four))
        // A too-short night does not count as a usable night.
        XCTAssertNil(SleepStager.personalBaseline(from: four + [summary(99, 3, epochs: 100)]))
        let five = [50.0, 52, 54, 56, 58].map { summary($0) }
        let baseline = try XCTUnwrap(SleepStager.personalBaseline(from: five))
        XCTAssertEqual(baseline.medianHR, 54, accuracy: 1e-9)
        XCTAssertEqual(baseline.madHR, 3, accuracy: 1e-9)
        XCTAssertEqual(baseline.nights, 5)
        // One extreme night (illness) must not drag the median far.
        let withOutlier = [50.0, 52, 54, 56, 58, 95].map { summary($0) }
        XCTAssertEqual(try XCTUnwrap(SleepStager.personalBaseline(from: withOutlier)).medianHR, 55, accuracy: 1e-9)
    }

    func testPriorNightBaselinesNeverUseTheNightOrLaterNights() {
        let nights: [SleepStager.NightHRSummary?] = (0..<7).map { summary(50 + 2 * Double($0)) }
        let baselines = SleepStager.priorNightBaselines(nights)
        XCTAssertEqual(baselines.count, 7)
        XCTAssertTrue(baselines[0..<5].allSatisfy { $0 == nil })
        XCTAssertEqual(baselines[5]?.medianHR, 54)
        XCTAssertEqual(baselines[5]?.nights, 5)
        XCTAssertEqual(baselines[6]?.medianHR, 55)
        // The window is bounded to the previous 28 nights.
        let many: [SleepStager.NightHRSummary?] = (0..<40).map { summary(50 + Double($0)) }
        let capped = SleepStager.priorNightBaselines(many)
        XCTAssertEqual(capped[39]?.nights, 28)
        XCTAssertEqual(capped[39]?.medianHR, 74.5)
        // Nights without usable data are skipped, not counted.
        var gappy: [SleepStager.NightHRSummary?] = [nil] + (0..<6).map { summary(50 + Double($0)) }
        XCTAssertNil(SleepStager.priorNightBaselines(gappy)[5])
        XCTAssertNotNil(SleepStager.priorNightBaselines(gappy)[6])
        gappy[3] = nil
        XCTAssertNil(SleepStager.priorNightBaselines(gappy)[6])
    }

    func testLeaveOneOutExcludesTheNightItself() {
        let nights: [SleepStager.NightHRSummary?] = [50, 52, 54, 56, 58, 60].map { summary($0) }
        let baselines = SleepStager.leaveOneOutBaselines(nights)
        XCTAssertEqual(baselines[0]?.medianHR, 56)
        XCTAssertEqual(baselines[0]?.nights, 5)
        XCTAssertEqual(baselines[5]?.medianHR, 54)
    }

    func testPersonalizedVariantsRunAndConserveDuration() {
        let baseline = SleepStager.V2Options.PersonalHRBaseline(medianHR: 55, madHR: 3, nights: 20)
        let variants = SleepStagerReplay.personalizedVariants(baseline: baseline)
        XCTAssertEqual(variants.map(\.name), ["robust_hr_deep_0_4_personal", "candidate_v2_personal"])
        XCTAssertEqual(variants.compactMap { $0.v2?.personalBaseline }.count, 2)
        XCTAssertEqual(variants[1].v2?.rmssdRequiresQuiescence, true)
        let data = night(standardNight)
        let comparison = SleepStagerReplay.run(samples: data.samples, period: data.period, variants: variants)
        for result in comparison.allResults {
            XCTAssertTrue(result.conservationHolds, result.name)
        }
    }

    // MARK: - Aggregation and CSV

    func testAblationAggregateCSVIsDeterministicAndCorrect() {
        let nights: [[String: [String: Double]]] = [
            ["a": ["deep": -50], "b": ["deep": -10]],
            ["a": ["deep": 10], "b": ["deep": -20]]
        ]
        let csv = SleepStagerReplay.ablationAggregateCSV(nights: nights)
        let expected = "variant,metric,nights,mean_abs_error_min,median_abs_error_min,signed_bias_min,worst_abs_error_min\n"
            + "a,deep,2,30,30,-20,50\n"
            + "b,deep,2,15,15,-15,20\n"
        XCTAssertEqual(csv, expected)
        XCTAssertEqual(csv, SleepStagerReplay.ablationAggregateCSV(nights: nights))
    }

    func testTraceCSVHasNewColumnsAndStableWidth() {
        let data = night(standardNight)
        let comparison = SleepStagerReplay.run(samples: data.samples, period: data.period)
        let header = SleepStagerReplay.traceHeader.split(separator: ",").map(String.init)
        XCTAssertTrue(header.contains("sdnn_ms"))
        XCTAssertTrue(header.contains("nn_beats"))
        XCTAssertTrue(header.contains("nn_coverage"))
        XCTAssertTrue(header.contains("nn_coverage_raw"))
        XCTAssertTrue(header.contains("nn_over_delivery"))
        let candidate = comparison.variants.first { $0.name == "candidate_v2" }
        XCTAssertNotNil(candidate)
        let csv = SleepStagerReplay.traceCSV(trace: candidate?.trace ?? [], variant: "candidate_v2",
                                             algorithmVersion: "test", timezoneIdentifier: "GMT",
                                             sessionID: "s1")
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertGreaterThan(lines.count, 1)
        for line in lines {
            XCTAssertEqual(line.split(separator: ",", omittingEmptySubsequences: false).count, header.count)
        }
        let errors = SleepStagerReplay.variantErrors(comparison, reference: .init(deep: 150))
        XCTAssertEqual(errors.count, comparison.allResults.count)
        XCTAssertNotNil(errors["v1_production"]?["deep"])
    }
}

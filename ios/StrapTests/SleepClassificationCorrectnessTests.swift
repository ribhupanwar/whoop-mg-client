import Foundation
import XCTest
@testable import Strap

/// Deterministic software regressions. These fixtures carry no hardware or PSG
/// ground truth and do not assert that one physiological candidate is better.
final class SleepClassificationCorrectnessTests: XCTestCase {
    private let start = 1_800_000_000

    private func sample(_ offset: Int, hr: Int = 60, rr: [Int] = [1000],
                        motion: Double? = 0, state: Int? = 2,
                        gravity: (Double, Double, Double)? = (0, 0, 1)) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(offset), unix: UInt32(start + offset), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion,
            gravityXG: gravity?.0, gravityYG: gravity?.1, gravityZG: gravity?.2,
            sleepState: state)
    }

    private func period(offset: Int = 0, seconds: Int) -> SleepPeriod {
        SleepPeriod(startUnix: start + offset, endUnix: start + offset + seconds - 1,
                    quietFraction: 0.9, meanHR: 60, wakeEvents: 0)
    }

    private func traced(_ samples: [V18Sample], period: SleepPeriod,
                        options: SleepStager.V2Options? = nil)
        -> (staging: SleepStaging, trace: [SleepStager.StageDecisionEvidence]) {
        var trace: [SleepStager.StageDecisionEvidence] = []
        let staging = SleepStager.stage(samples: samples, period: period,
                                        decisionSink: { trace = $0 }, v2: options)
        return (staging, trace)
    }

    private func assertFinite(_ trace: [SleepStager.StageDecisionEvidence],
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(trace.isEmpty, file: file, line: line)
        for row in trace {
            for value in [row.deepEmission, row.remEmission, row.lightEmission,
                          row.wakeEmission, row.localMargin, row.deepGatePenalty,
                          row.v2DeepHRTerm, row.v2DeepRMSSDTerm, row.localHRZ] {
                XCTAssertTrue(value.isFinite, "non-finite score at \(row.startUnix)", file: file, line: line)
            }
        }
    }

    func testInvalidExperimentalNumbersReturnNeutralOptions() {
        for invalid in [Double.nan, Double.infinity, -Double.infinity] {
            var options = SleepStager.V2Options()
            options.flatnessGateScale = invalid
            options.deepPriorOffset = invalid
            options.lightToDeepTransitionScale = invalid
            options.deepToLightTransitionScale = invalid
            options.robustHRDeepWeight = invalid
            options.rmssdDeepWeight = invalid
            options.maxRRArtifactFraction = invalid
            options.minNNCoverage = invalid
            XCTAssertEqual(options.sanitized(), SleepStager.V2Options())
        }
    }

    func testFiniteExtremeCoefficientsCannotOverflowEmissions() {
        let samples = (0..<1200).map { index in
            sample(index, hr: index < 900 ? 55 : 85)
        }
        let window = period(seconds: 1200)
        let mutations: [(inout SleepStager.V2Options) -> Void] = [
            { $0.flatnessGateScale = Double.greatestFiniteMagnitude },
            { $0.deepPriorOffset = Double.greatestFiniteMagnitude },
            { $0.robustHRDeepWeight = Double.greatestFiniteMagnitude },
            { $0.rmssdDeepWeight = -Double.greatestFiniteMagnitude }
        ]
        for mutate in mutations {
            var options = SleepStager.V2Options()
            mutate(&options)
            let result = traced(samples, period: window, options: options)
            assertFinite(result.trace)
            XCTAssertTrue(SleepStagerReplay.conservationHolds(result.staging, period: window))
        }
    }

    func testSanitizationPreservesFailClosedCoverageAndValidExperimentalValues() {
        var options = SleepStager.V2Options()
        options.minNNCoverage = 1.5 // Existing intentional "withhold all" research gate.
        options.minRMSSDPairs = 0
        options.maxRRArtifactFraction = 2
        options.flatnessGateScale = -1
        options.lightToDeepTransitionScale = -1
        options.deepToLightTransitionScale = -1
        let safe = options.sanitized()
        XCTAssertGreaterThan(safe.minNNCoverage, 1)
        XCTAssertEqual(safe.minRMSSDPairs, 20)
        XCTAssertEqual(safe.maxRRArtifactFraction, 0.2)
        XCTAssertEqual(safe.flatnessGateScale, 1)
        XCTAssertEqual(safe.lightToDeepTransitionScale, 1)
        XCTAssertEqual(safe.deepToLightTransitionScale, 1)
        XCTAssertEqual(SleepStager.V2Options.candidate.sanitized(), SleepStager.V2Options.candidate)
        for item in SleepStager.V2Options.ablations {
            XCTAssertEqual(item.options.sanitized(), item.options, item.name)
        }
    }

    func testTransitionRowsStayFiniteNonnegativeAndNormalized() {
        let neutral = SleepStager.transitionProbabilities()
        for scale in [0, 1, 2, 100, Double.greatestFiniteMagnitude,
                      -1, Double.nan, Double.infinity, -Double.infinity] {
            let table = SleepStager.transitionProbabilities(
                lightToDeepScale: scale, deepToLightScale: scale)
            for stage in SleepStage.allCases {
                guard let row = table[stage] else { return XCTFail("missing transition row") }
                XCTAssertEqual(Set(row.keys), Set(SleepStage.allCases))
                XCTAssertTrue(row.values.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
                XCTAssertEqual(row.values.reduce(0, +), 1, accuracy: 1e-12)
            }
            if !scale.isFinite || scale < 0 { XCTAssertEqual(table, neutral) }
        }
        let saturated = SleepStager.transitionProbabilities(
            lightToDeepScale: Double.greatestFiniteMagnitude,
            deepToLightScale: Double.greatestFiniteMagnitude)
        XCTAssertEqual(saturated[.light]?[.deep] ?? -1, 0.91, accuracy: 1e-12)
        XCTAssertEqual(saturated[.light]?[.light], 0)
        XCTAssertEqual(saturated[.deep]?[.light] ?? -1, 0.986, accuracy: 1e-12)
        XCTAssertEqual(saturated[.deep]?[.deep], 0)
    }

    func testEqualScoreTieUsesExistingStageOrder() {
        let equal: [SleepStage: Double] = [.deep: 0, .rem: 0, .light: 0, .wake: 0]
        XCTAssertEqual(SleepStager.viterbi([equal]), [.deep])
        XCTAssertEqual(SleepStager.viterbi([]), [])
    }

    func testLocalLightWinnerDoesNotMakeQuietWakeSequenceImpossible() {
        let strongWake: [SleepStage: Double] = [.deep: -100, .rem: -100, .light: -100, .wake: 100]
        let quiet: [SleepStage: Double] = [.deep: -100, .rem: -100, .light: log(0.5), .wake: log(0.1)]
        XCTAssertGreaterThan(quiet[.light]!, quiet[.wake]!)
        XCTAssertEqual(SleepStager.viterbi([strongWake, quiet]), [.wake, .wake])
        XCTAssertEqual(SleepStager.viterbi([strongWake, quiet, quiet]), [.wake, .light, .light])
        // This is a decoder counterexample, not a complete physiological night.
    }

    func testFlatnessMidrankChangesTiesAndUntiedRanksButNotMissingFallback() {
        XCTAssertEqual(SleepStager.percentileRank([0, 0, 0], 0), 1)
        XCTAssertEqual(SleepStager.percentileRank([0, 0, 0], 0, midrank: true), 0.5)
        let mixed = [0.0, 0, 1, 2]
        XCTAssertEqual(SleepStager.percentileRank(mixed, 0), 0.5)
        XCTAssertEqual(SleepStager.percentileRank(mixed, 0, midrank: true), 0.25)
        XCTAssertEqual(SleepStager.percentileRank(mixed, 1, midrank: true), 0.625)
        XCTAssertEqual(SleepStager.percentileRank([1, 2, 3, 4], 2), 0.5)
        XCTAssertEqual(SleepStager.percentileRank([1, 2, 3, 4], 2, midrank: true), 0.375)
        XCTAssertEqual(SleepStager.percentileRank([], nil), 0.5)
        XCTAssertEqual(SleepStager.percentileRank(mixed, nil, midrank: true), 0.5)
    }

    func testMidrankCandidateIsSelectableAndDoesNotChangeV1Defaults() {
        let samples = (0..<600).map { sample($0) }
        let window = period(seconds: 600)
        let v1 = traced(samples, period: window)
        let defaults = traced(samples, period: window, options: .init())
        XCTAssertEqual(v1.staging, defaults.staging)
        XCTAssertEqual(v1.trace.map(\.deepEmission), defaults.trace.map(\.deepEmission))
        var options = SleepStager.V2Options()
        options.midrankFlatnessRank = true
        let shadow = traced(samples, period: window, options: options)
        XCTAssertTrue(v1.trace.allSatisfy { $0.flatPercentile == 1 && $0.deepGatePenalty == 3.75 })
        XCTAssertTrue(shadow.trace.allSatisfy { $0.flatPercentile == 0.5 && $0.deepGatePenalty == 1.25 })
    }

    func testMissingFlatnessPenaltyIsSeparateFromMidrank() throws {
        let samples = [sample(0)]
        let window = period(seconds: 1)
        let v1 = try XCTUnwrap(traced(samples, period: window).trace.first)
        XCTAssertNil(v1.hrFlat11)
        XCTAssertNil(v1.flatPercentile)
        XCTAssertEqual(v1.deepGatePenalty, 1.25)
        var midrank = SleepStager.V2Options()
        midrank.midrankFlatnessRank = true
        XCTAssertEqual(try XCTUnwrap(traced(samples, period: window, options: midrank).trace.first)
            .deepGatePenalty, 1.25)
        midrank.missingFlatnessNeutral = true
        XCTAssertEqual(try XCTUnwrap(traced(samples, period: window, options: midrank).trace.first)
            .deepGatePenalty, 0)
    }

    func testObservedEmptySecondsAloneCannotEstablishBeatContinuity() {
        let observed = Set(0...100)
        XCTAssertTrue(SleepStager.beatSecondsContiguous(0, 1, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(0, 2, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(0, 100, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(0, 2, observed: nil))
    }

    func testBeatContinuityRejectsInvalidAndNonmonotonicEndpoints() {
        let observed = Set(0...4)
        XCTAssertFalse(SleepStager.beatSecondsContiguous(1, 1, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(2, 1, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(.nan, 1, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(0, .infinity, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(-.infinity, 1, observed: observed))
        XCTAssertFalse(SleepStager.beatSecondsContiguous(0, Double.greatestFiniteMagnitude, observed: observed))
    }

    func testPairRetentionIsDistinctFromCleanBeatCoverage() throws {
        let beats: [(t: Double, rr: Double)] = (0..<40).map { index in
            (t: Double(index * 2), rr: 1500)
        }
        let quality = SleepStager.rrQuality(beats, expectedBeats: 40,
                                            observedSeconds: Set(0...80))
        XCTAssertEqual(quality.nnBeats, 40)
        XCTAssertEqual(try XCTUnwrap(quality.nnCoverage), 1)
        XCTAssertEqual(quality.eligibleAdjacentPairs, 39)
        XCTAssertEqual(quality.pairs, 0)
        XCTAssertEqual(try XCTUnwrap(quality.adjacentPairRetention), 0)
        XCTAssertNil(quality.rmssd)
        XCTAssertNil(SleepStager.rrQuality([]).adjacentPairRetention)
    }

    func testRRArtifactAndTimestampFailuresNeverJoinNewPairs() {
        var beats: [(t: Double, rr: Double)] = (0..<41).map { index in
            (t: Double(index), rr: index == 20 ? 1900 : 1000)
        }
        let artifact = SleepStager.rrQuality(beats, observedSeconds: Set(0...41))
        XCTAssertEqual(artifact.nnBeats, 40)
        XCTAssertEqual(artifact.pairs, 38)
        XCTAssertEqual(artifact.eligibleAdjacentPairs, 38)
        beats[20] = (t: 19, rr: 1000)
        let duplicateTime = SleepStager.rrQuality(beats)
        XCTAssertEqual(duplicateTime.pairs, 38)
        beats[20] = (t: .nan, rr: 1000)
        XCTAssertEqual(SleepStager.rrQuality(beats).pairs, 38)
    }

    func testStrictRespiratoryCandidateDoesNotPoolAcrossRejectedBeat() {
        let first: [(t: Double, rr: Double)] = (0..<6).map { index in
            (t: Double(index), rr: 1000 + 30 * sin(Double(index)))
        }
        let second: [(t: Double, rr: Double)] = (6..<12).map { index in
            (t: Double(index), rr: 1000 + 30 * sin(Double(index)))
        }
        for invalid in [Double.nan, 2500, 1900] {
            let broken = first + [(t: 5.5, rr: invalid)] + second
            // 1900 is in range but violates the local artifact screen.
            XCTAssertNil(SleepStager.strictRespRegularity(broken))
        }
        XCTAssertNotNil(SleepStager.strictRespRegularity(first + second))
    }

    func testStrictRRShadowPreservesRejectedSlotsAsPairBoundaries() throws {
        let samples = (0..<60).map { index in
            let rr = 1000 + 20 * (index % 3)
            return sample(index, rr: [rr, 2500, rr])
        }
        let window = period(seconds: 60)
        let defaultResult = traced(samples, period: window, options: .init())
        var strict = SleepStager.V2Options()
        strict.strictRRContinuity = true
        let strictResult = traced(samples, period: window, options: strict)
        let legacy = try XCTUnwrap(defaultResult.trace.first)
        let corrected = try XCTUnwrap(strictResult.trace.first)
        XCTAssertEqual(legacy.nnBeats, 120)
        XCTAssertEqual(corrected.nnBeats, 120)
        XCTAssertEqual(legacy.rrPairs, 119)
        XCTAssertEqual(corrected.rrPairs, 59)
        XCTAssertEqual(corrected.rrEligibleAdjacentPairs, 59)
        XCTAssertEqual(try XCTUnwrap(corrected.rrArtifactFraction), 1.0 / 3.0, accuracy: 1e-12)
        XCTAssertNil(corrected.respReg)
        XCTAssertEqual(SleepStager.stage(samples: samples, period: window), defaultResult.staging)
        XCTAssertTrue(SleepStager.V2Options.ablations.contains { $0.name == "strict_rr_continuity" })
    }

    func testMissingEpochAndPartialBoundariesConserveOnlyLabelledTime() {
        let seconds = 1800
        let gap = 600..<660
        let samples = (7..<(seconds + 7)).filter { !gap.contains($0) }.map { sample($0) }
        let window = period(offset: 7, seconds: seconds)
        for options in [nil, SleepStager.V2Options(), SleepStager.V2Options.candidate] {
            let result = traced(samples, period: window, options: options)
            XCTAssertEqual(result.staging.totalMinutes * 60, Double(seconds - gap.count), accuracy: 1e-9)
            XCTAssertTrue(SleepStagerReplay.conservationHolds(result.staging, period: window))
            XCTAssertEqual(result.staging.segments.first?.startUnix, window.startUnix)
            XCTAssertEqual(result.staging.segments.last?.endUnix, window.endUnix + 1)
            XCTAssertFalse(result.staging.segments.contains {
                $0.startUnix < start + gap.upperBound && $0.endUnix > start + gap.lowerBound
            })
            XCTAssertFalse(result.trace.contains { gap.contains($0.startUnix - start) })
        }
    }

    func testFinalTraceLabelsAgreeWithPublishedSegmentsAfterOverrides() {
        let samples = (0..<1200).map { index in
            sample(index, hr: index < 300 ? 80 : 60,
                   motion: index < 300 ? 0.3 : 0, state: 3)
        }
        let window = period(seconds: 1200)
        let result = traced(samples, period: window)
        XCTAssertFalse(result.trace.isEmpty)
        XCTAssertTrue(result.trace.prefix(10).allSatisfy { $0.finalStage == .wake })
        for row in result.trace {
            let segment = result.staging.segments.first {
                $0.startUnix <= row.startUnix && $0.endUnix >= row.endUnixExclusive
            }
            XCTAssertEqual(segment?.stage, row.finalStage)
            if row.sequenceWinner != row.finalStage {
                XCTAssertTrue(["state3_up_run", "pre_onset_wake"].contains(row.overrideReason ?? ""))
            }
        }
        XCTAssertTrue(result.trace.dropFirst(10).allSatisfy { $0.overrideReason != "state3_up_run" })
    }

    func testReplayDoesNotCountStageChangesAcrossUnclassifiedGaps() {
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start, endUnix: start + 30, stage: .light),
                       SleepStageSegment(startUnix: start + 90, endUnix: start + 120, stage: .wake),
                       SleepStageSegment(startUnix: start + 120, endUnix: start + 150, stage: .rem)],
            deepMinutes: 0, lightMinutes: 0.5, remMinutes: 0.5, wakeMinutes: 0.5,
            epochs: 3, hrCoverage: 0.6, reason: nil)
        let summary = SleepStagerReplay.summarize(staging, period: period(seconds: 150))
        XCTAssertEqual(summary.transitions, 1)
        XCTAssertEqual(summary.unclassifiedMinutes, 1)
    }

    func testPersonalBaselineUsesOnlyEarlierUsableNights() throws {
        func night(_ hr: Double, epochs: Int = 120) -> SleepStager.NightHRSummary {
            .init(medianHR: hr, madHR: 2, validEpochs: epochs)
        }
        let history: [SleepStager.NightHRSummary?] = [night(50), nil, night(52), night(54),
                                                      night(56), night(58), night(60), night(150)]
        let original = SleepStager.priorNightBaselines(history)
        XCTAssertNil(original[5])
        XCTAssertEqual(try XCTUnwrap(original[6]).medianHR, 54)
        var changed = history
        changed[6] = night(180)
        changed[7] = night(190)
        XCTAssertEqual(SleepStager.priorNightBaselines(changed)[6], original[6])
        XCTAssertNil(SleepStager.personalBaseline(from: [night(50), night(52), night(54),
                                                         night(56), night(58, epochs: 119)]))
        XCTAssertNil(SleepStager.priorNightBaselines(history, window: 4)[7])
    }

    func testInvalidPersonalBaselineCannotAlterRobustHRReference() {
        let samples = (0..<1200).map { sample($0, hr: $0 < 900 ? 55 : 70) }
        let window = period(seconds: 1200)
        var options = SleepStager.V2Options()
        options.robustHRDeepWeight = 0.4
        let reference = traced(samples, period: window, options: options)
        for baseline in [
            SleepStager.V2Options.PersonalHRBaseline(medianHR: 60, madHR: .greatestFiniteMagnitude, nights: 10),
            .init(medianHR: .greatestFiniteMagnitude, madHR: 2, nights: 10),
            .init(medianHR: 60, madHR: -1, nights: 10),
            .init(medianHR: .nan, madHR: 2, nights: 10)
        ] {
            options.personalBaseline = baseline
            let actual = traced(samples, period: window, options: options)
            XCTAssertEqual(actual.trace.map(\.robustHRZ), reference.trace.map(\.robustHRZ))
            XCTAssertEqual(actual.staging, reference.staging)
        }
    }
}

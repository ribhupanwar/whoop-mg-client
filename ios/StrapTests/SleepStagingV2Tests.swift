import Foundation
import XCTest
@testable import Strap

/// Synthetic engineering tests for the opt-in Sleep Staging V2 shadow candidate.
/// They establish plumbing, invariants and determinism. They do NOT establish
/// physiological accuracy; real-night validation is a separate, pending gate.
final class SleepStagingV2Tests: XCTestCase {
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
        var hasRR = true
    }

    private let start = 1_800_000_000

    private func row(_ unix: Int, hr: Int, rr: [Int], accel: Double,
                     gravity: (Double, Double, Double), state: Int?) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
            recordIndex: UInt32(truncatingIfNeeded: unix), unix: UInt32(truncatingIfNeeded: unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: accel,
            gravityXG: gravity.0, gravityYG: gravity.1, gravityZG: gravity.2,
            stepCounter: nil, stepCadence: nil, activityClass: nil,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: state, cardiacFlags: nil,
            hrQualityFlags: nil, spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent, signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func night(_ blocks: [Block], seed: UInt64 = 7) -> (samples: [V18Sample], period: SleepPeriod) {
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
                samples.append(row(unix, hr: hr, rr: block.hasRR ? [beat] : [],
                                   accel: moving ? 0.3 : 0.01, gravity: gravity, state: block.state))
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

    private func traceOf(_ samples: [V18Sample], _ period: SleepPeriod, v2: SleepStager.V2Options?)
        -> (SleepStaging, [SleepStager.StageDecisionEvidence]) {
        var trace: [SleepStager.StageDecisionEvidence] = []
        let staging = SleepStager.stage(samples: samples, period: period,
                                        decisionSink: { trace = $0 }, v2: v2)
        return (staging, trace)
    }

    // MARK: - Preservation of V1

    func testAllDefaultV2OptionsReproduceProductionV1() {
        let data = night(standardNight)
        let v1 = SleepStager.stage(samples: data.samples, period: data.period)
        let v2 = SleepStager.stage(samples: data.samples, period: data.period,
                                   decisionSink: nil, v2: SleepStager.V2Options())
        XCTAssertEqual(v1, v2)
        XCTAssertFalse(v1.segments.isEmpty)
    }

    func testExtendedTraceDoesNotChangeLabelsForV1OrV2() {
        let data = night(standardNight)
        for options in [nil, SleepStager.V2Options.candidate] as [SleepStager.V2Options?] {
            let plain = SleepStager.stage(samples: data.samples, period: data.period,
                                          decisionSink: nil, v2: options)
            let traced = traceOf(data.samples, data.period, v2: options)
            XCTAssertEqual(plain, traced.0)
            XCTAssertFalse(traced.1.isEmpty)
        }
    }

    func testRepeatedRefreshIsStable() {
        let data = night(standardNight)
        let first = SleepStager.stage(samples: data.samples, period: data.period,
                                      decisionSink: nil, v2: .candidate)
        for _ in 0..<2 {
            XCTAssertEqual(first, SleepStager.stage(samples: data.samples, period: data.period,
                                                    decisionSink: nil, v2: .candidate))
        }
    }

    func testDuplicateAndOutOfOrderRecordsDoNotChangeStaging() {
        let data = night(standardNight)
        let baseline = SleepStager.stage(samples: data.samples, period: data.period,
                                         decisionSink: nil, v2: .candidate)
        var shuffled = data.samples
        shuffled.reverse()
        let duplicated = shuffled + data.samples.prefix(500)
        XCTAssertEqual(baseline, SleepStager.stage(samples: duplicated, period: data.period,
                                                   decisionSink: nil, v2: .candidate))
    }

    // MARK: - Conservation and missing data

    func testDurationConservationAcrossAllVariants() {
        let data = night(standardNight)
        let comparison = SleepStagerReplay.run(samples: data.samples, period: data.period)
        XCTAssertTrue(comparison.defaultsReproduceV1)
        for result in [comparison.v1] + comparison.variants {
            XCTAssertTrue(result.conservationHolds, result.name)
            let s = result.summary
            XCTAssertEqual(s.deepMinutes + s.lightMinutes + s.remMinutes + s.wakeMinutes
                           + s.unclassifiedMinutes, s.windowMinutes, accuracy: 1e-6, result.name)
        }
    }

    func testLongTelemetryGapIsUnclassifiedNotAwake() {
        let data = night(standardNight)
        let gapStart = start + 100 * 60
        let gapEnd = gapStart + 15 * 60
        let samples = data.samples.filter { !(gapStart..<gapEnd).contains($0.unix) }
        let result = SleepStagerReplay.run(samples: samples, period: data.period, variants: [])
        XCTAssertGreaterThanOrEqual(result.v1.summary.unclassifiedMinutes, 14)
        XCTAssertTrue(result.v1.conservationHolds)
        XCTAssertFalse(result.v1.trace.contains { gapStart <= $0.startUnix && $0.startUnix < gapEnd })
    }

    func testMissingRRNeverCreatesRMSSDTermAndIsFlagged() {
        var blocks = standardNight
        for index in blocks.indices { blocks[index].hasRR = false }
        let data = night(blocks)
        let traced = traceOf(data.samples, data.period, v2: .candidate)
        XCTAssertFalse(traced.1.isEmpty)
        for row in traced.1 {
            XCTAssertNil(row.rmssd)
            XCTAssertEqual(row.v2DeepRMSSDTerm, 0)
            XCTAssertTrue(row.missingFeatures.contains("rmssd_qualified"))
            XCTAssertTrue(row.missingFeatures.contains("resp_regularity"))
        }
    }

    func testRRQualityKnownValueAndGates() {
        let clean = (0..<40).map { (t: Double($0), rr: $0 % 2 == 0 ? 990.0 : 1010.0) }
        let quality = SleepStager.rrQuality(clean)
        XCTAssertEqual(quality.pairs, 39)
        XCTAssertEqual(try XCTUnwrap(quality.rmssd), 20.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(quality.artifactFraction), 0, accuracy: 1e-9)
        // Too few pairs: RMSSD is withheld, never estimated.
        XCTAssertNil(SleepStager.rrQuality(Array(clean.prefix(10))).rmssd)
        // Out-of-range intervals are artifacts and never form pairs.
        let invalid = (0..<40).map { (t: Double($0), rr: 5000.0) }
        let rejected = SleepStager.rrQuality(invalid)
        XCTAssertNil(rejected.rmssd)
        XCTAssertEqual(rejected.pairs, 0)
        XCTAssertEqual(try XCTUnwrap(rejected.artifactFraction), 1, accuracy: 1e-9)
        // A packet gap breaks continuity: no pair spans missing seconds.
        var gapped: [(t: Double, rr: Double)] = []
        for offset in [0, 100] {
            for index in 0..<20 {
                let timestamp = Double(index + offset)
                let rr = 1000.0 + Double(index % 2)
                gapped.append((t: timestamp, rr: rr))
            }
        }
        XCTAssertEqual(SleepStager.rrQuality(gapped).pairs, 38)
        XCTAssertEqual(SleepStager.rrQuality([]).pairs, 0)
        XCTAssertNil(SleepStager.rrQuality([]).artifactFraction)
    }

    // MARK: - Ablation switches act only where intended

    func testDeepLatencyAblationRemovesOnlyThatPenalty() {
        let data = night(standardNight)
        let v1 = traceOf(data.samples, data.period, v2: nil)
        var options = SleepStager.V2Options()
        options.deepLatencyGuardEnabled = false
        let ablated = traceOf(data.samples, data.period, v2: options)
        XCTAssertTrue(v1.1.contains { $0.deepLatencyPenalty > 0 })
        XCTAssertTrue(ablated.1.allSatisfy { $0.deepLatencyPenalty == 0 })
        XCTAssertEqual(v1.1.map(\.remLatencyPenalty), ablated.1.map(\.remLatencyPenalty))
    }

    func testFlatnessGateScaleZeroRemovesGatePenalty() {
        let data = night(standardNight)
        var options = SleepStager.V2Options()
        options.flatnessGateScale = 0
        let traced = traceOf(data.samples, data.period, v2: options)
        XCTAssertTrue(traced.1.allSatisfy { $0.deepGatePenalty == 0 })
        let v1 = traceOf(data.samples, data.period, v2: nil)
        XCTAssertTrue(v1.1.contains { $0.deepGatePenalty > 0 })
    }

    func testTransitionAndPriorAblationsKeepConservation() {
        let data = night(standardNight)
        for change in [{ (o: inout SleepStager.V2Options) in o.lightToDeepTransitionScale = 3 },
                       { (o: inout SleepStager.V2Options) in o.deepPriorOffset = 1.0 },
                       { (o: inout SleepStager.V2Options) in o.deepToLightTransitionScale = 0.5 },
                       { (o: inout SleepStager.V2Options) in o.deepToLightTransitionScale = 2.0 },
                       { (o: inout SleepStager.V2Options) in o.remClockPriorEnabled = false },
                       { (o: inout SleepStager.V2Options) in o.state3WakeOverrideEnabled = false },
                       { (o: inout SleepStager.V2Options) in o.quietWakeCardiacUnclipped = true }] {
            var options = SleepStager.V2Options()
            change(&options)
            let staging = SleepStager.stage(samples: data.samples, period: data.period,
                                            decisionSink: nil, v2: options)
            XCTAssertTrue(SleepStagerReplay.conservationHolds(staging, period: data.period))
        }
    }

    // MARK: - Relative HR evidence

    func testRelativeHRTermRequiresMeasuredQuiescenceAndIsBounded() {
        let data = night(standardNight)
        var options = SleepStager.V2Options()
        options.robustHRDeepWeight = 0.4
        let traced = traceOf(data.samples, data.period, v2: options)
        var nonzero = 0
        for row in traced.1 where row.v2DeepHRTerm != 0 {
            nonzero += 1
            XCTAssertEqual(row.moveFrac ?? 0, 0)
            XCTAssertEqual(row.dynamicMotionFraction ?? 0, 0)
            XCTAssertLessThanOrEqual(abs(row.v2DeepHRTerm), 0.4 * 3 + 1e-9)
        }
        XCTAssertGreaterThan(nonzero, 0)
        // Low-HR still block (minutes 40-80) sits below the night's median.
        let blockMiddle = traced.1.filter {
            ($0.startUnix - start) >= 55 * 60 && ($0.startUnix - start) < 70 * 60
        }
        XCTAssertFalse(blockMiddle.isEmpty)
        XCTAssertTrue(blockMiddle.allSatisfy { ($0.robustHRZ ?? 0) < 0 })
    }

    func testPersonalBaselineIgnoredBelowFiveNightsAndBoundedAbove() {
        let data = night(standardNight)
        var none = SleepStager.V2Options()
        none.robustHRDeepWeight = 0.4
        var few = none
        few.personalBaseline = .init(medianHR: 90, madHR: 10, nights: 4)
        XCTAssertEqual(traceOf(data.samples, data.period, v2: none).0,
                       traceOf(data.samples, data.period, v2: few).0)
        var many = none
        many.personalBaseline = .init(medianHR: 90, madHR: 10, nights: 60)
        let blended = traceOf(data.samples, data.period, v2: many)
        let plain = traceOf(data.samples, data.period, v2: none)
        XCTAssertTrue(blended.1.allSatisfy { ($0.robustHRZ ?? 0).isFinite && abs($0.robustHRZ ?? 0) <= 3 })
        XCTAssertNotEqual(blended.1.compactMap(\.robustHRZ), plain.1.compactMap(\.robustHRZ),
                          "a mature baseline must shift the reference, but only by the bounded blend")
    }

    // MARK: - State 3

    func testLatchedQuietState3IsNotForcedAwakeButActiveRunIs() {
        var blocks = standardNight
        blocks[3].state = 3                       // quiet latched state 3, 30 min
        blocks[6] = Block(minutes: 20, hr: 80, amplitude: 6, moveProbability: 0.5, state: 3)
        let data = night(blocks)
        let traced = traceOf(data.samples, data.period, v2: nil)
        let up = traced.1.filter(\.bandState3Epoch)
        XCTAssertFalse(up.isEmpty)
        for row in up where (row.dynamicMotionFraction ?? 0) >= 0.25 {
            XCTAssertEqual(row.finalStage, .wake)
        }
        for row in up where (row.moveFrac ?? 1) == 0 && (row.dynamicMotionFraction ?? 1) == 0
            && row.jerkMax < 1e-9 {
            XCTAssertNotEqual(row.overrideReason, "state3_up_run")
        }
    }

    // MARK: - Replay, export, aggregation

    func testReplayIsDeterministicAndCSVShapeIsStable() {
        let data = night(standardNight)
        let a = SleepStagerReplay.run(samples: data.samples, period: data.period)
        let b = SleepStagerReplay.run(samples: data.samples, period: data.period)
        XCTAssertEqual(SleepStagerReplay.summaryCSV(night: "n1", comparison: a),
                       SleepStagerReplay.summaryCSV(night: "n1", comparison: b))
        let columns = SleepStagerReplay.traceHeader.split(separator: ",").count
        let csv = SleepStagerReplay.traceCSV(trace: a.v1.trace, variant: "v1_production",
                                             algorithmVersion: "test", timezoneIdentifier: "GMT",
                                             sessionID: "s1")
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, a.v1.trace.count + 1)
        for line in lines {
            XCTAssertEqual(line.split(separator: ",", omittingEmptySubsequences: false).count, columns)
        }
    }

    func testReferenceErrorsAndAggregateStatistics() {
        let summary = SleepStagerReplay.Summary(
            deepMinutes: 100, lightMinutes: 235, remMinutes: 140, wakeMinutes: 34,
            unclassifiedMinutes: 0, windowMinutes: 509, transitions: 3, validEpochs: 1000)
        let reference = SleepStagerReplay.Reference(deep: 150, light: 218, rem: 121, wake: 21)
        let errors = SleepStagerReplay.signedErrors(summary, reference: reference)
        XCTAssertEqual(errors["deep"], -50)
        XCTAssertEqual(errors["restorative"], -31)
        XCTAssertEqual(errors["total_sleep"], -14)
        let partial = SleepStagerReplay.signedErrors(summary, reference: .init(deep: 150))
        XCTAssertNil(partial["restorative"])
        let aggregate = SleepStagerReplay.aggregate([["deep": -50], ["deep": 10], ["deep": -20]])
        let deep = try? XCTUnwrap(aggregate["deep"])
        XCTAssertEqual(deep?.nights, 3)
        XCTAssertEqual(deep?.meanAbsoluteError ?? 0, 80.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(deep?.medianAbsoluteError, 20)
        XCTAssertEqual(deep?.signedBias ?? 0, -20, accuracy: 1e-9)
        XCTAssertEqual(deep?.worstAbsoluteError, 50)
    }
}

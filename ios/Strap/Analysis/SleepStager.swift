import Foundation

/// Four-stage sleep stager over a window the actigraphy detector already found.
///
/// This is an APPROXIMATION, not PSG-validated staging. It exists because the
/// v18 stream carries the three channels a transparent rule stager needs — 1 Hz
/// HR, beat-to-beat R-R and a gravity vector — and a labelled estimate is more
/// useful than silence. Every surface that shows these stages labels them as an
/// estimate.
///
/// The recipe follows the published approach NOOP's SleepStagerV2 documents,
/// reimplemented here from the description (no code copied):
///   1. per-night z-scores of HR, 5-minute HR variability, movement fraction
///      and R-R RSA regularity;
///   2. a deep gate on the night's own 12-minute HR-flatness percentile;
///   3. a soft sleep-cycle prior (deep early, REM rising) plus REM/deep latency
///      guards measured from one session-level sustained onset;
///   4. a wake gate on peak jerk relative to the night's own quiescent floor;
///   5. Viterbi smoothing with a sticky transition matrix.
///
/// Two deliberate departures: staging refuses below 50 % HR coverage instead of
/// collapsing to "all light", and the latency guards run in absolute minutes so
/// a long window cannot stretch them.
///
/// Four-class agreement for rules of this family on wrist data is low, so treat
/// the hypnogram as a plausible shape, never as a clinical reading.
///
/// V2 shadow candidate (opt-in): `V2Options` switches. `V2Options()` reproduces
/// production V1 exactly (asserted by tests). Every non-default switch is a
/// hypothesis to be ablated against retained nights, never a tuned constant.
enum SleepStager {
    static let epochS = 30
    static let minHRCoverage = 0.5
    static let minBeatsPerEpoch = 12

    private static let stageOrder: [SleepStage] = [.deep, .rem, .light, .wake]
    private static let baseLogPrior: [SleepStage: Double] = [
        .light: log(0.50), .deep: log(0.15), .rem: log(0.22), .wake: log(0.10)
    ]

    private static let deepGateThreshold = 0.25
    private static let deepGateSlope = 5.0
    private static let jerkFloorMoveMult = 38.0
    private static let jerkFloorGateMult = 55.0
    private static let motionGateBoost = 2.0
    private static let respWeight = 0.6

    private static let remLatencyPenalty = 3.0
    private static let remLatencyMinutes = 60.0
    private static let deepLatencyPenalty = 3.0
    private static let deepLatencyMinutes = 20.0
    private static let onsetSustainedEpochs = 10

    private static let rrMinMS = 300.0
    private static let rrMaxMS = 2000.0
    private static let respResampleHz = 4.0
    private static let respBandHz = (lo: 0.15, hi: 0.40)

    private static let transition: [SleepStage: [SleepStage: Double]] = [
        .deep: [.deep: 0.86, .rem: 0.007, .light: 0.126, .wake: 0.007],
        .rem: [.deep: 0.005, .rem: 0.88, .light: 0.10, .wake: 0.015],
        .light: [.deep: 0.06, .rem: 0.06, .light: 0.85, .wake: 0.03],
        .wake: [.deep: 0.0, .rem: 0.0, .light: 0.10, .wake: 0.90]
    ]

    // MARK: - V2 shadow options

    /// Opt-in V2 candidate / ablation switches. All defaults reproduce V1.
    struct V2Options: Equatable {
        /// Bounded multi-night HR baseline. Ignored below 5 nights; blend weight
        /// is min(0.5, nights / 28) so the night's own data always dominates.
        struct PersonalHRBaseline: Equatable {
            var medianHR: Double
            var madHR: Double
            var nights: Int
        }

        /// false removes the V1 subtraction of up to 3.0 from Deep during the
        /// first 20 minutes after session onset (ablation of audit finding 3).
        var deepLatencyGuardEnabled = true
        /// true gives an epoch with no 12-minute HR-flatness value no Deep gate
        /// penalty instead of V1's median-rank penalty of 1.25 (finding 7).
        var missingFlatnessNeutral = false
        /// Multiplies the rank-based flatness gate (finding 2). 1 = V1.
        var flatnessGateScale = 1.0
        /// Additive Deep log-prior offset (finding 3). 0 = V1.
        var deepPriorOffset = 0.0
        /// Scales Light->Deep transition probability, renormalised against
        /// Light->Light (finding 4). 1 = V1.
        var lightToDeepTransitionScale = 1.0
        /// Shadow-only Deep->Light exit sensitivity; preserve the V1 row at 1.
        var deepToLightTransitionScale = 1.0
        /// Shadow-only Light->REM entry sensitivity; preserve the V1 row at 1.
        var lightToRemTransitionScale = 1.0
        /// Disable the REM clock bonus independently of the REM latency guard.
        var remClockPriorEnabled = true
        /// Shadow-only multiplier on the positive late-night REM clock prior.
        /// 1.0 = V1 (+0.60 * clock); 0.5 halves synthetic clock bias when
        /// autonomicRatioWeight supplies physiological REM discrimination.
        var remClockPriorScale = 1.0
        /// Disable only the firmware state-3 post-classification override.
        var state3WakeOverrideEnabled = true
        /// Test unclipped cardiac wake evidence during measured quiescence.
        var quietWakeCardiacUnclipped = false
        /// Weight of a robust, quiescence-gated relative-HR term for Deep.
        /// Term = -weight * clamp((HR - centre) / scale, -3, 3). 0 = off.
        var robustHRDeepWeight = 0.0
        var personalBaseline: PersonalHRBaseline?
        /// Weight of a quality-gated epoch RMSSD z-score for Deep. 0 = off.
        var rmssdDeepWeight = 0.0
        var minRMSSDPairs = 20
        var maxRRArtifactFraction = 0.2
        /// Minimum fraction of the beats expected from the window's measured
        /// HR that must survive as clean NN beats before RMSSD may score. 0 = no
        /// coverage gate (neutral default).
        var minNNCoverage = 0.0
        /// true lets the RMSSD term score only epochs with positive evidence of
        /// motion quiescence, like the relative-HR term. Wrist-PPG interbeat
        /// intervals are least reliable during movement.
        var rmssdRequiresQuiescence = false
        /// Shadow-only. Percentile for the flatness gate uses the midrank
        /// (values below plus half the ties) instead of V1's upper bound, so a
        /// tied low group is not ranked as if it sat above the 75th percentile.
        var midrankFlatnessRank = false
        /// Shadow-only. Preserve staging-rejected RR slots as boundaries and
        /// split RSA at rejected beats. Never infer beat continuity from HR in
        /// an empty RR second: V18 packet anchor/order remain unverified.
        var strictRRContinuity = false
        /// Shadow-only. Allow bounded positive cardiac wake evidence during
        /// measured quiescence only when corroborated by simultaneous local/robust
        /// HR elevation and 5-minute HR variability (protecting low-variability REM).
        var quietWakeCorroborated = false
        /// Validated V4 autonomic sympathetic/parasympathetic balance weight on
        /// quality-gated `log(SDNN / RMSSD)` z-score (+w for REM, -2/3 w for Deep).
        /// 0 = V1 neutral.
        var autonomicRatioWeight = 0.0
        /// Validated V4 corroborated quiet-wake cardiac gate during quiescence.
        /// Requires simultaneous elevated night-relative or local HR and HR variability.
        var quietWakeCorroboratedV4 = false
        /// Shadow-only. Optional epoch-aligned multimodal inputs (V21/V22 motion
        /// artifact veto and clean-25Hz V20/V26 optical corroboration) bound to
        /// the exact device, archive revision, and sleep session.
        var multimodalEpochsByStart: [Int: MultimodalEpochInput]? = nil

        /// Replaces non-finite or out-of-domain experimental values with the V1
        /// neutral setting. Without this, one NaN reaches the Viterbi scores and
        /// selects stages silently.
        func sanitized() -> V2Options {
            // Arithmetic safety, not a physiological weight limit. Even a
            // representable Int-sized epoch array can accumulate these bounded
            // coefficients without overflowing Double. Finite alone is unsafe
            // (e.g. greatestFiniteMagnitude * the 3.75 flatness penalty).
            let arithmeticLimit = sqrt(Double.greatestFiniteMagnitude)
            func coefficient(_ value: Double, _ neutral: Double) -> Double {
                value.isFinite && abs(value) <= arithmeticLimit ? value : neutral
            }
            func nonNegative(_ value: Double, _ neutral: Double) -> Double {
                value.isFinite && value >= 0 ? value : neutral
            }
            var options = self
            options.flatnessGateScale = coefficient(nonNegative(flatnessGateScale, 1.0), 1.0)
            options.deepPriorOffset = coefficient(deepPriorOffset, 0)
            options.lightToDeepTransitionScale = nonNegative(lightToDeepTransitionScale, 1.0)
            options.deepToLightTransitionScale = nonNegative(deepToLightTransitionScale, 1.0)
            options.lightToRemTransitionScale = nonNegative(lightToRemTransitionScale, 1.0)
            options.remClockPriorScale = coefficient(nonNegative(remClockPriorScale, 1.0), 1.0)
            options.robustHRDeepWeight = coefficient(robustHRDeepWeight, 0)
            options.rmssdDeepWeight = coefficient(rmssdDeepWeight, 0)
            options.autonomicRatioWeight = coefficient(nonNegative(autonomicRatioWeight, 0), 0)
            // A larger positive requirement intentionally withholds the feature.
            options.minRMSSDPairs = minRMSSDPairs > 0 ? minRMSSDPairs : 20
            options.maxRRArtifactFraction = maxRRArtifactFraction.isFinite
                && (0...1).contains(maxRRArtifactFraction) ? maxRRArtifactFraction : 0.2
            // Values >1 intentionally withhold RMSSD (existing gate ablation).
            // Keep that fail-closed sentinel instead of turning the gate off.
            options.minNNCoverage = nonNegative(minNNCoverage, 0)
            if let baseline = personalBaseline,
               baseline.nights < 0 || !baseline.medianHR.isFinite || !baseline.madHR.isFinite
                || !(35...220).contains(baseline.medianHR) || !(0...185).contains(baseline.madHR) {
                // Summaries originate from the same accepted HR range. These
                // bounds reject malformed inputs; they do not change HR gates.
                options.personalBaseline = nil
            }
            if let multimodal = multimodalEpochsByStart {
                options.multimodalEpochsByStart = multimodal.filter { key, item in
                    key == item.startUnix && item.endUnixExclusive > item.startUnix
                }
            }
            return options
        }

        /// Hypothesis candidate. Chosen from physiology and the source audit,
        /// NOT fitted to any night. Requires multi-night validation.
        static var candidate: V2Options {
            var options = V2Options()
            options.missingFlatnessNeutral = true
            options.robustHRDeepWeight = 0.4
            options.rmssdDeepWeight = 0.3
            options.minNNCoverage = 0.5
            options.rmssdRequiresQuiescence = true
            return options
        }

        /// V3 shadow candidate extending `candidate` with midrank flatness,
        /// strict RR continuity, and corroborated quiet-awake discrimination.
        static var candidateV3: V2Options {
            var options = candidate
            options.midrankFlatnessRank = true
            options.strictRRContinuity = true
            options.quietWakeCorroborated = true
            return options
        }

        /// V4 shadow profile (reported Python reference benchmark on
        /// 8,223 clinical DOD-H PSG epochs: kappa 0.159->0.231, Macro F1 0.352->0.410,
        /// REM F1 0.297->0.407, Deep F1 0.455->0.491; and 20 real WHOOP 5.0 MG nights:
        /// Deep 18.6%->23.9%, REM 13.4%->23.4%, Light 68.0%->52.8%, Wake F1 0.50->0.54).
        static var candidateV4: V2Options {
            var options = V2Options()
            options.missingFlatnessNeutral = true
            options.midrankFlatnessRank = true
            options.autonomicRatioWeight = 0.45
            options.quietWakeCorroboratedV4 = true
            return options
        }

        /// Additional V4 candidate for native replay. Use the same scoring model
        /// but refuse autonomic evidence from low-coverage or motion-corrupted RR.
        static var candidateV4QualityGated: V2Options {
            var options = candidateV4
            options.strictRRContinuity = true
            options.minNNCoverage = 0.5
            options.rmssdRequiresQuiescence = true
            return options
        }

        /// V5 shadow candidate extending `candidateV4QualityGated` with REM
        /// consolidation (`lightToRemTransitionScale = 0.5`, `remClockPriorScale = 0.5`)
        /// and gentle Deep consolidation (`deepToLightTransitionScale = 0.75`).
        /// Replayed across 21 retained main nights (>= 3h) against 322-night WHOOP
        /// personal reference (Deep 25.9%, REM 22.9%, Light 51.3%, Wake 13.1%):
        /// eliminates V4's REM over-calling/fragmentation (33.0% / 12.0 bouts ->
        /// ~24.8% / 8.6 bouts) while preserving V4's quiet-awake recovery (~14.1%).
        static var candidateV5: V2Options {
            var options = candidateV4QualityGated
            options.lightToRemTransitionScale = 0.5
            options.remClockPriorScale = 0.5
            options.deepToLightTransitionScale = 0.75
            return options
        }

        /// One-factor-at-a-time ablations plus the combined candidate. The
        /// first entry must equal V1; replay asserts that.
        static var ablations: [(name: String, options: V2Options)] {
            func with(_ change: (inout V2Options) -> Void) -> V2Options {
                var options = V2Options()
                change(&options)
                return options
            }
            return [
                ("v2_defaults_equal_v1", V2Options()),
                ("no_deep_latency_guard", with { $0.deepLatencyGuardEnabled = false }),
                ("missing_flatness_neutral", with { $0.missingFlatnessNeutral = true }),
                ("flatness_midrank", with { $0.midrankFlatnessRank = true }),
                ("strict_rr_continuity", with { $0.strictRRContinuity = true }),
                ("flatness_gate_half", with { $0.flatnessGateScale = 0.5 }),
                ("deep_prior_plus_0_6", with { $0.deepPriorOffset = 0.6 }),
                ("light_to_deep_x2", with { $0.lightToDeepTransitionScale = 2.0 }),
                ("deep_to_light_half", with { $0.deepToLightTransitionScale = 0.5 }),
                ("deep_to_light_x2", with { $0.deepToLightTransitionScale = 2.0 }),
                ("rem_clock_prior_off", with { $0.remClockPriorEnabled = false }),
                ("state3_wake_override_off", with { $0.state3WakeOverrideEnabled = false }),
                ("quiet_wake_cardiac_unclipped", with { $0.quietWakeCardiacUnclipped = true }),
                ("quiet_wake_corroborated", with { $0.quietWakeCorroborated = true }),
                ("robust_hr_deep_0_4", with { $0.robustHRDeepWeight = 0.4 }),
                ("rmssd_deep_0_3", with { $0.rmssdDeepWeight = 0.3 }),
                ("rmssd_deep_0_3_coverage_only", with {
                    $0.rmssdDeepWeight = 0.3
                    $0.minNNCoverage = 0.5
                }),
                ("rmssd_deep_0_3_quiescence_only", with {
                    $0.rmssdDeepWeight = 0.3
                    $0.rmssdRequiresQuiescence = true
                }),
                ("rmssd_deep_0_3_gated", with {
                    $0.rmssdDeepWeight = 0.3
                    $0.minNNCoverage = 0.5
                    $0.rmssdRequiresQuiescence = true
                }),
                ("candidate_v2", candidate),
                ("candidate_v3", candidateV3),
                ("candidate_v4", candidateV4),
                ("candidate_v4_quality_gated", candidateV4QualityGated),
                ("candidate_v5", candidateV5)
            ]
        }
    }

    // MARK: - Public entry

    /// Observation-only trace of this classifier's actual decisions, not
    /// reference-product or PSG ground truth. Scores are log-emissions, not
    /// calibrated probabilities. `localMargin` is a heuristic score gap.
    struct StageDecisionEvidence: Encodable {
        let startUnix: Int
        let endUnixExclusive: Int
        let localWinnerBeforeGuard: SleepStage
        let localWinnerAfterGuard: SleepStage
        let sequenceWinner: SleepStage
        var finalStage: SleepStage
        let deepEmission: Double
        let remEmission: Double
        let deepLatencyPenalty: Double
        let remLatencyPenalty: Double
        let respiratoryFeaturePresent: Bool
        // Extended epoch diagnostics (additive; nil/default when not measured).
        var hr: Double? = nil
        var hrVar: Double? = nil
        var hrFlat11: Double? = nil
        var moveFrac: Double? = nil
        var dynamicMotionFraction: Double? = nil
        var jerkMax: Double = 0
        var respReg: Double? = nil
        /// RR statistics span the epoch +-90 s (about 3.5 minutes), not 30 s.
        var rmssd: Double? = nil
        var sdnn: Double? = nil
        var rrPairs: Int = 0
        var rrEligibleAdjacentPairs: Int = 0
        var rrAdjacentPairRetention: Double? = nil
        var nnBeats: Int = 0
        var rrArtifactFraction: Double? = nil
        var nnCoverage: Double? = nil
        var nnCoverageRaw: Double? = nil
        var nnOverDelivery: Bool? = nil
        var localHRZ: Double = 0
        var robustHRZ: Double? = nil
        var flatPercentile: Double? = nil
        var deepGatePenalty: Double = 0
        var zVar: Double = 0
        var zMove: Double = 0
        var clock: Double = 0
        var cycleDeepPrior: Double = 0
        var cycleRemPrior: Double = 0
        var v2DeepHRTerm: Double = 0
        var v2DeepRMSSDTerm: Double = 0
        var lightEmission: Double = 0
        var wakeEmission: Double = 0
        var localMargin: Double = 0
        var missingFeatures: [String] = []
        var bandState3Epoch: Bool = false
        var overrideReason: String? = nil
        var v2Enabled: Bool = false
    }

    static func stage(samples: [V18Sample], period: SleepPeriod) -> SleepStaging {
        stage(samples: samples, period: period, decisionSink: nil)
    }

    static func stage(samples: [V18Sample], period: SleepPeriod,
                      decisionSink: (([StageDecisionEvidence]) -> Void)?,
                      shadowV16: Bool = false,
                      v2: V2Options? = nil) -> SleepStaging {
        let v2 = v2.map { $0.sanitized() }
        let start = period.startUnix
        let end = period.endUnix + 1  // SleepPeriod's end is inclusive
        guard end > start else {
            return SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
                wakeMinutes: 0, epochs: 0, hrCoverage: 0, reason: "empty sleep window"
            )
        }
        // Match the physiological HR gate used by sleep detection and resting HRV.
        // One timestamp contributes at most one worn second, regardless of replay.
        var records: [Int: V18Sample] = [:]
        for sample in samples where sample.unix >= start && sample.unix < end {
            guard sample.wearing, (35...220).contains(sample.heartRate) else { continue }
            if let previous = records[sample.unix], !preferRecord(sample, over: previous) {
                continue
            }
            records[sample.unix] = sample
        }

        var secHR: [Int: Double] = [:]
        var secGravity: [Int: (Double, Double, Double)] = [:]
        var rrBySecond: [Int: [Double]] = [:]
        var secDynamicAccel: [Int: Double] = [:]
        for (second, sample) in records {
            secHR[second] = Double(sample.heartRate)
            secGravity[second] = finiteGravity(sample)
            rrBySecond[second] = (v2?.strictRRContinuity ?? false)
                ? sample.rrIntervalsMS.map(Double.init) : validRR(sample)
            if let accel = sample.dynamicAccelG, accel.isFinite, accel >= 0 {
                secDynamicAccel[second] = accel
            }
        }

        let epochs = features(
            start: start, end: end, secHR: secHR, secGravity: secGravity,
            secDynamicAccel: secDynamicAccel, rrBySecond: rrBySecond, shadowV16: shadowV16,
            v2: v2
        )
        let coverage = Double(secHR.count) / Double(end - start)
        let validEpochCount = epochs.filter { $0.hr != nil }.count
        let percent = Int((coverage * 100).rounded())
        let coverageReason = coverage < minHRCoverage
            ? "heart rate covers \(percent)% of the sleep window; full-night scoring needs at least 50%"
            : nil
        // Retain measured epochs in a partial night; never label missing time.
        // A minimum hour of valid epochs is needed for a partial hypnogram.
        if coverageReason != nil && validEpochCount < 120 {
            return SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
                wakeMinutes: 0, epochs: validEpochCount, hrCoverage: coverage,
                reason: coverageReason
            )
        }

        var evidence: [Int: StageDecisionEvidence]? = decisionSink == nil ? nil : [:]
        var labels = labelsForValidRuns(epochs, evidence: &evidence, shadowV16: shadowV16, v2: v2)
        guard labels.count == epochs.count else {
            return SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
                wakeMinutes: 0, epochs: validEpochCount, hrCoverage: coverage,
                reason: "staging produced no labels"
            )
        }

        // V18 band state 3 is a coarse "up" hint, not a sleep-stage label.
        // A sustained, well-covered 5-minute up run is strong evidence of wake
        // and should not be smoothed into deep/light by the physiological model.
        // Short bathroom/movement intervals remain part of the same night and
        // are left to the normal stage classifier.
        // One pass through the worn seconds instead of a full-night scan
        // for each epoch; preserve the existing 80% up-state wake gate.
        var upSecondsByEpoch: [Int: Int] = [:]
        for sample in records.values where sample.sleepState == 3 {
            let index = absoluteEpochIndex(unix: sample.unix, sessionStart: start)
            guard index >= 0, index < epochs.count,
                  epochs[index].start <= sample.unix,
                  sample.unix < epochs[index].end else { continue }
            upSecondsByEpoch[index, default: 0] += 1
        }
        let upEpochs = epochs.enumerated().map { index, epoch -> Bool in
            let duration = epoch.end - epoch.start
            guard duration > 0 else { return false }
            return Double(upSecondsByEpoch[index, default: 0]) / Double(duration) >= 0.8
        }
        var state3Override = Set<Int>()
        var runStart: Int?
        for index in 0...upEpochs.count {
            let isUp = index < upEpochs.count && upEpochs[index]
            if isUp {
                if runStart == nil { runStart = index }
            } else if let first = runStart {
                if (v2?.state3WakeOverrideEnabled ?? true) && index - first >= (shadowV16 ? 4 : 10) {
                    // State=3 can remain latched after a brief bathroom trip.
                    // Preserve a physiologically quiet return-to-bed tail for
                    // normal staging instead of forcing the entire up run awake.
                    // A genuinely active up epoch remains wake evidence.
                    for stageIndex in first..<index {
                        let epoch = epochs[stageIndex]
                        let active = (epoch.dynamicMotionFraction ?? 0) >= 0.25
                            || (epoch.moveFrac ?? 0) >= 0.20
                            || epoch.jerkMax > epoch.jerkScale * jerkFloorGateMult
                        if active && (!shadowV16 || epoch.hr != nil) {
                            if labels[stageIndex] != .wake { state3Override.insert(stageIndex) }
                            labels[stageIndex] = .wake
                        }
                    }
                }
                runStart = nil
            }
        }

        if let decisionSink, var trace = evidence {
            for (index, epoch) in epochs.enumerated() {
                if let final = labels[index] {
                    trace[epoch.start]?.finalStage = final
                    trace[epoch.start]?.bandState3Epoch = upEpochs[index]
                    if let sequence = trace[epoch.start]?.sequenceWinner, sequence != final {
                        trace[epoch.start]?.overrideReason =
                            state3Override.contains(index) ? "state3_up_run" : "pre_onset_wake"
                    }
                }
            }
            decisionSink(trace.values.sorted { $0.startUnix < $1.startUnix })
        }

        var segments: [SleepStageSegment] = []
        for (index, epoch) in epochs.enumerated() {
            guard let stage = labels[index] else { continue }
            if let last = segments.last, last.stage == stage, last.endUnix == epoch.start {
                segments[segments.count - 1] = SleepStageSegment(
                    startUnix: last.startUnix, endUnix: epoch.end, stage: stage
                )
            } else {
                segments.append(
                    SleepStageSegment(startUnix: epoch.start, endUnix: epoch.end, stage: stage)
                )
            }
        }

        var deep = 0.0
        var light = 0.0
        var rem = 0.0
        var wake = 0.0
        for segment in segments {
            switch segment.stage {
            case .deep: deep += segment.minutes
            case .light: light += segment.minutes
            case .rem: rem += segment.minutes
            case .wake: wake += segment.minutes
            }
        }

        return SleepStaging(
            segments: segments, deepMinutes: deep, lightMinutes: light,
            remMinutes: rem, wakeMinutes: wake, epochs: validEpochCount,
            hrCoverage: coverage, reason: coverageReason
        )
    }

    /// Feature epochs are anchored to absolute 30-second boundaries, with
    /// a clipped first epoch for non-aligned session starts.
    static func absoluteEpochIndex(unix: Int, sessionStart: Int) -> Int {
        let gridStart = sessionStart - ((sessionStart % epochS + epochS) % epochS)
        return (unix - gridStart) / epochS
    }

    // MARK: - Features

    private static func validRR(_ sample: V18Sample) -> [Double] {
        sample.rrIntervalsMS.filter { (Int(rrMinMS)...Int(rrMaxMS)).contains($0) }.map { Double($0) }
    }

    private static func finiteGravity(_ sample: V18Sample) -> (Double, Double, Double)? {
        guard let x = sample.gravityXG, let y = sample.gravityYG, let z = sample.gravityZG,
              x.isFinite, y.isFinite, z.isFinite else { return nil }
        return (x, y, z)
    }

    /// Select one whole packet, rather than averaging HR or concatenating replayed beats.
    private static func preferRecord(_ sample: V18Sample, over previous: V18Sample) -> Bool {
        let rr = validRR(sample)
        let oldRR = validRR(previous)
        if rr.count != oldRR.count { return rr.count > oldRR.count }
        let gravity = finiteGravity(sample)
        let oldGravity = finiteGravity(previous)
        if (gravity != nil) != (oldGravity != nil) { return gravity != nil }
        if sample.header.subsecQ15 != previous.header.subsecQ15 {
            return sample.header.subsecQ15 < previous.header.subsecQ15
        }
        if sample.header.recordIndex != previous.header.recordIndex {
            return sample.header.recordIndex < previous.header.recordIndex
        }
        if sample.heartRate != previous.heartRate { return sample.heartRate < previous.heartRate }
        // A payload tie-break selects a packet; the beat order inside it is unchanged.
        if rr != oldRR { return rr.lexicographicallyPrecedes(oldRR) }
        if let a = gravity, let b = oldGravity {
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1 != b.1 { return a.1 < b.1 }
            if a.2 != b.2 { return a.2 < b.2 }
        }
        return false
    }

    /// Sparse prefix moments of measured integer-bpm seconds. No filling
    /// missing seconds or changing feature windows. Storage scales with
    /// observed seconds rather than the timestamp span.
    struct HRWindowMoments {
        private let times: [Int]
        private let sums: [Double]
        private let squares: [Double]

        init(seconds: [Int: Double]) {
            let ordered = seconds.sorted { $0.key < $1.key }
            var t: [Int] = []
            var s: [Double] = [0]
            var q: [Double] = [0]
            t.reserveCapacity(ordered.count)
            s.reserveCapacity(ordered.count + 1)
            q.reserveCapacity(ordered.count + 1)
            for (second, value) in ordered {
                t.append(second)
                s.append(s[s.count - 1] + value)
                q.append(q[q.count - 1] + value * value)
            }
            times = t
            sums = s
            squares = q
        }

        private func lowerBound(_ value: Int) -> Int {
            var lo = 0
            var hi = times.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if times[mid] < value { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        func standardDeviation(lo: Int, hi: Int) -> Double? {
            guard hi > lo else { return nil }
            let first = lowerBound(lo)
            let last = lowerBound(hi)
            let count = last - first
            guard count >= 2 else { return nil }
            let mean = (sums[last] - sums[first]) / Double(count)
            let meanSquare = (squares[last] - squares[first]) / Double(count)
            return sqrt(max(0, meanSquare - mean * mean))
        }
    }

    /// Quality-gated beat-interval statistics. Never repairs or invents beats:
    /// a pair needs two consecutive measured, artifact-free beats within one
    /// packet-second step. RMSSD is withheld below `minPairs` pairs and SDNN
    /// below `max(2, minPairs)` clean NN beats.
    ///
    /// `nnCoverage` is clean NN beats divided by the beats the window's measured
    /// HR implies (sum of HR / 60 over seconds that have HR). It exposes missing
    /// beats, which `artifactFraction` (over delivered beats only) cannot.
    struct RRQuality: Equatable {
        let rmssd: Double?
        let sdnn: Double?
        let pairs: Int
        let nnBeats: Int
        let artifactFraction: Double?
        let nnCoverage: Double?
        let nnCoverageRaw: Double?
        /// Adjacent clean array entries before the timestamp continuity gate.
        /// This is an observed candidate-pair denominator, NOT true beat count.
        var eligibleAdjacentPairs: Int = 0
        var adjacentPairRetention: Double? {
            eligibleAdjacentPairs > 0 ? Double(pairs) / Double(eligibleAdjacentPairs) : nil
        }
        var nnOverDelivery: Bool? { nnCoverageRaw.map { $0 > 1 } }
    }

    private static func cleanRRMask(_ beats: [(t: Double, rr: Double)]) -> [Bool] {
        var clean = [Bool](repeating: false, count: beats.count)
        for index in beats.indices {
            let rr = beats[index].rr
            guard rr.isFinite, beats[index].t.isFinite, (rrMinMS...rrMaxMS).contains(rr) else { continue }
            let neighbors = beats[max(0, index - 2)...min(beats.count - 1, index + 2)]
                .map(\.rr).filter { $0.isFinite && (rrMinMS...rrMaxMS).contains($0) }
            let median = Stats.median(neighbors)
            clean[index] = abs(rr - median) <= 0.20 * median
        }
        return clean
    }

    static func rrQuality(_ beats: [(t: Double, rr: Double)], minPairs: Int = 20,
                          expectedBeats: Double? = nil,
                          observedSeconds: Set<Int>? = nil) -> RRQuality {
        let count = beats.count
        func rawCoverage(_ clean: Int) -> Double? {
            guard let expected = expectedBeats, expected.isFinite, expected > 0 else { return nil }
            let ratio = Double(clean) / expected
            return ratio.isFinite ? ratio : nil
        }
        func coverage(_ clean: Int) -> Double? { rawCoverage(clean).map { min(1, $0) } }
        guard count > 0 else {
            return RRQuality(rmssd: nil, sdnn: nil, pairs: 0, nnBeats: 0,
                             artifactFraction: nil, nnCoverage: coverage(0), nnCoverageRaw: rawCoverage(0))
        }
        guard count >= 3, count <= 2048 else {
            return RRQuality(rmssd: nil, sdnn: nil, pairs: 0, nnBeats: 0,
                             artifactFraction: count < 3 ? nil : 1,
                             nnCoverage: count < 3 ? coverage(0) : nil,
                             nnCoverageRaw: count < 3 ? rawCoverage(0) : nil)
        }
        let clean = cleanRRMask(beats)
        var sumSquares = 0.0
        var pairs = 0
        var eligiblePairs = 0
        for index in 1..<count where clean[index] && clean[index - 1] {
            eligiblePairs += 1
            guard beats[index].t > beats[index - 1].t,
                  beatSecondsContiguous(beats[index - 1].t, beats[index].t, observed: observedSeconds)
            else { continue }
            let diff = beats[index].rr - beats[index - 1].rr
            sumSquares += diff * diff
            pairs += 1
        }
        var cleanRR: [Double] = []
        for index in 0..<count where clean[index] { cleanRR.append(beats[index].rr) }
        let cleanCount = cleanRR.count
        let artifact = 1 - Double(cleanCount) / Double(count)
        let rmssd: Double? = pairs >= max(1, minPairs) ? sqrt(sumSquares / Double(pairs)) : nil
        let sdnn: Double? = cleanCount >= max(2, minPairs) ? Stats.sampleStdev(cleanRR) : nil
        return RRQuality(rmssd: rmssd, sdnn: sdnn, pairs: pairs, nnBeats: cleanCount,
                         artifactFraction: artifact, nnCoverage: coverage(cleanCount),
                         nnCoverageRaw: rawCoverage(cleanCount), eligibleAdjacentPairs: eligiblePairs)
    }

    /// The V1 floor-second rule is a conservative packet-continuity check, not
    /// proof of adjacent physiological beats. Measured HR in an empty RR second
    /// must NEVER relax it. An observed set may only restrict the endpoints.
    static func beatSecondsContiguous(_ before: Double, _ after: Double, observed: Set<Int>?) -> Bool {
        guard before.isFinite, after.isFinite, after > before else { return false }
        let lo = floor(before)
        let hi = floor(after)
        guard hi - lo <= 1 else { return false }
        if let observed {
            guard let first = Int(exactly: lo), let last = Int(exactly: hi),
                  observed.contains(first), observed.contains(last) else { return false }
        }
        return true
    }

    private struct RawFeature {
        let start: Int
        let end: Int
        let hr: Double?
        let hrVar: Double?
        let hrFlat11: Double?
        let jerks: [Double]
        let gravityPairCount: Int
        let jerkMax: Double
        let dynamicMotionFraction: Double?
        let respReg: Double?
        let rr: RRQuality?
        let clock: Double
        let minutes: Double
    }

    private struct Epoch {
        let start: Int
        let end: Int
        let hr: Double?
        let hrVar: Double?
        let hrFlat11: Double?
        let moveFrac: Double?
        let jerkMax: Double
        let respReg: Double?
        let rmssd: Double?
        let sdnn: Double?
        let rrPairs: Int
        let rrEligibleAdjacentPairs: Int
        let rrAdjacentPairRetention: Double?
        let nnBeats: Int
        let rrArtifactFraction: Double?
        let nnCoverage: Double?
        let nnCoverageRaw: Double?
        let nnOverDelivery: Bool?
        let clock: Double
        let jerkScale: Double
        let dynamicMotionFraction: Double?
        let minutes: Double
    }

    private struct EmissionDetail {
        var localHRZ = 0.0
        var robustHRZ: Double? = nil
        var flatPercentile: Double? = nil
        var gatePenalty = 0.0
        var zVar = 0.0
        var zMove = 0.0
        var cycleDeepPrior = 0.0
        var cycleRemPrior = 0.0
        var hrTerm = 0.0
        var rmssdTerm = 0.0
        var missing: [String] = []
    }

    private static func features(
        start: Int,
        end: Int,
        secHR: [Int: Double],
        secGravity: [Int: (Double, Double, Double)],
        secDynamicAccel: [Int: Double],
        rrBySecond: [Int: [Double]], shadowV16: Bool,
        v2: V2Options?
    ) -> [Epoch] {
        let span = Double(end - start)

        let moments = HRWindowMoments(seconds: secHR)
        func windowStd(_ lo: Int, _ hi: Int) -> Double? {
            moments.standardDeviation(lo: max(start, lo), hi: min(end, hi))
        }
        // Optional shadow restriction, never permission to bridge empty RR.
        let strictRR = v2?.strictRRContinuity ?? false
        let observedSet: Set<Int>? = strictRR ? Set(secHR.keys) : nil

        var raws: [RawFeature] = []
        var allJerks: [Double] = []

        // Keep the absolute 30-second grid, clipping both boundary epochs.
        var gridStart = start - ((start % epochS + epochS) % epochS)
        while gridStart < end {
            let epochStart = max(start, gridStart)
            let epochEnd = min(end, gridStart + epochS)
            let hrs = (epochStart..<epochEnd).compactMap { secHR[$0] }
            let valid = Double(hrs.count) / Double(epochEnd - epochStart) >= minHRCoverage

            var jerks: [Double] = []
            let dynamicValues = (epochStart..<epochEnd).compactMap { secDynamicAccel[$0] }
            // Absolute dynamic acceleration complements orientation changes:
            // wrist motion can occur without a large gravity-vector delta.
            // Require dense coverage; never treat missing motion as wake.
            let dynamicMotionFraction = observedMotionFraction(
                moving: dynamicValues.filter { $0 >= 0.12 }.count,
                observed: dynamicValues.count, expected: epochEnd - epochStart
            )
            if valid {
                for second in epochStart..<epochEnd {
                    // Missing seconds are not consecutive motion observations.
                    guard second > epochStart,
                          let a = secGravity[second - 1], let b = secGravity[second] else { continue }
                    let dx = a.0 - b.0
                    let dy = a.1 - b.1
                    let dz = a.2 - b.2
                    let jerk = sqrt(dx * dx + dy * dy + dz * dz)
                    if jerk.isFinite { jerks.append(jerk) }
                }
                allJerks.append(contentsOf: jerks)
            }

            var beats: [(t: Double, rr: Double)] = []
            // Beats the measured HR implies for the same window; only seconds
            // with a measured HR contribute, so a gap in HR is not "missing beats".
            var expectedBeats = 0.0
            if valid {
                for second in max(start, epochStart - 90)..<min(end, epochEnd + 90) {
                    if let hr = secHR[second] { expectedBeats += hr / 60.0 }
                    guard let values = rrBySecond[second], !values.isEmpty else { continue }
                    // Subsecond beat times are unavailable: distribute the packet's
                    // beats within its second in their original acquisition order.
                    for (index, rr) in values.enumerated() {
                        beats.append((t: Double(second) + Double(index) / Double(values.count), rr: rr))
                    }
                }
            }

            let midpoint = (Double(epochStart) + Double(epochEnd)) / 2 - Double(start)
            raws.append(
                RawFeature(
                    start: epochStart,
                    end: epochEnd,
                    hr: valid ? Stats.mean(hrs) : nil,
                    hrVar: valid ? windowStd(epochStart - 150, epochEnd + 150) : nil,
                    hrFlat11: valid ? windowStd(epochStart - 330, epochEnd + 360) : nil,
                    jerks: jerks,
                    gravityPairCount: jerks.count,
                    jerkMax: jerks.max() ?? 0,
                    dynamicMotionFraction: dynamicMotionFraction,
                    respReg: valid
                        ? (shadowV16
                            ? shadowRespRegularity(beats)
                            : (strictRR ? strictRespRegularity(beats)
                                : respRegularity(beats)))
                        : nil,
                    rr: (valid && v2 != nil)
                        ? rrQuality(beats, minPairs: v2?.minRMSSDPairs ?? 20,
                                    expectedBeats: expectedBeats, observedSeconds: observedSet)
                        : nil,
                    clock: midpoint / span,
                    minutes: midpoint / 60.0
                )
            )
            gridStart += epochS
        }

        let jerkScale: Double
        if allJerks.isEmpty {
            jerkScale = 1e-6
        } else {
            let median = Stats.median(allJerks)
            jerkScale = median > 0 ? median : 1e-6
        }
        let moveThreshold = jerkScale * jerkFloorMoveMult

        return raws.map { raw in
            let moves = raw.jerks.filter { $0 > moveThreshold }.count
            return Epoch(
                start: raw.start,
                end: raw.end,
                hr: raw.hr,
                hrVar: raw.hrVar,
                hrFlat11: raw.hrFlat11,
                moveFrac: observedMotionFraction(moving: moves, observed: raw.gravityPairCount,
                                                  expected: raw.end - raw.start - 1),
                jerkMax: raw.jerkMax,
                respReg: raw.respReg,
                rmssd: raw.rr?.rmssd,
                sdnn: raw.rr?.sdnn,
                rrPairs: raw.rr?.pairs ?? 0,
                rrEligibleAdjacentPairs: raw.rr?.eligibleAdjacentPairs ?? 0,
                rrAdjacentPairRetention: raw.rr?.adjacentPairRetention,
                nnBeats: raw.rr?.nnBeats ?? 0,
                rrArtifactFraction: raw.rr?.artifactFraction,
                nnCoverage: raw.rr?.nnCoverage,
                nnCoverageRaw: raw.rr?.nnCoverageRaw,
                nnOverDelivery: raw.rr?.nnOverDelivery,
                clock: raw.clock,
                jerkScale: jerkScale,
                dynamicMotionFraction: raw.dynamicMotionFraction,
                minutes: raw.minutes
            )
        }
    }

    /// Peakedness of RSA power in 0.15-0.40 Hz over a 4 Hz resampled tachogram.
    /// `observedSeconds` may restrict known endpoints but never permit bridging
    /// empty seconds. The default keeps the V1 rule.
    static func respRegularity(_ beats: [(t: Double, rr: Double)],
                               observedSeconds: Set<Int>? = nil) -> Double? {
        // The packet's second is known even when within-second beat timing is
        // approximate. Empty RR packets or missing seconds are not measured RSA:
        // do not interpolate a tachogram across them, including long dropouts.
        var runs: [[(t: Double, rr: Double)]] = []
        for beat in beats {
            guard beat.t.isFinite, beat.rr.isFinite else { continue }
            if let previous = runs.last?.last,
               beat.t > previous.t,
               beatSecondsContiguous(previous.t, beat.t, observed: observedSeconds) {
                runs[runs.count - 1].append(beat)
            } else {
                runs.append([beat])
            }
        }
        // A long flat or insufficient fragment must not hide a shorter usable
        // measured run. Equal-length ties retain chronological acquisition order.
        let ordered = runs.enumerated().sorted {
            $0.element.count == $1.element.count ? $0.offset < $1.offset
                : $0.element.count > $1.element.count
        }
        for run in ordered {
            if let value = contiguousRespRegularity(run.element) { return value }
        }
        return nil
    }

    /// One-factor shadow candidate: same V1 spectral statistic and band, but
    /// split at every range/artifact rejection before interpolation. No new
    /// beat times are inferred. Decoder-discarded slots cannot be recovered.
    static func strictRespRegularity(_ beats: [(t: Double, rr: Double)]) -> Double? {
        guard beats.count >= minBeatsPerEpoch, beats.count <= 2048 else { return nil }
        let clean = cleanRRMask(beats)
        var runs: [[(t: Double, rr: Double)]] = []
        var current: [(t: Double, rr: Double)] = []
        func flush() {
            if !current.isEmpty { runs.append(current); current.removeAll(keepingCapacity: true) }
        }
        for index in beats.indices {
            let beat = beats[index]
            guard clean[index] else { flush(); continue }
            if let previous = current.last,
               !beatSecondsContiguous(previous.t, beat.t, observed: nil) { flush() }
            current.append(beat)
        }
        flush()
        for run in runs.enumerated().sorted(by: {
            $0.element.count == $1.element.count ? $0.offset < $1.offset
                : $0.element.count > $1.element.count
        }) {
            if let value = contiguousRespRegularity(run.element), value.isFinite { return value }
        }
        return nil
    }

    private static func contiguousRespRegularity(_ beats: [(t: Double, rr: Double)], hann: Bool = false) -> Double? {
        guard beats.count >= minBeatsPerEpoch else { return nil }
        // The caller supplies chronological seconds and original within-packet order.
        guard let first = beats.first, let last = beats.last else { return nil }
        let t0 = first.t
        let t1 = last.t
        guard t1 > t0 else { return nil }

        let step = 1.0 / respResampleHz
        let count = Int(ceil((t1 - t0) / step - 1e-9))
        guard count >= 16 else { return nil }

        var grid = [Double](repeating: 0, count: count)
        var segment = 0
        for index in 0..<count {
            let time = t0 + step * Double(index)
            while segment < beats.count - 2 && beats[segment + 1].t < time {
                segment += 1
            }
            let a = beats[segment]
            let b = beats[segment + 1]
            if b.t <= a.t {
                grid[index] = a.rr
            } else {
                let fraction = min(max((time - a.t) / (b.t - a.t), 0), 1)
                grid[index] = a.rr + fraction * (b.rr - a.rr)
            }
        }

        let mean = Stats.mean(grid)
        for index in 0..<count {
            grid[index] -= mean
            if hann { grid[index] *= 0.5 * (1 - cos(2 * Double.pi * Double(index) / Double(count - 1))) }
        }

        let kLo = Int(ceil((hann ? 0.10 : respBandHz.lo) * step * Double(count)))
        let kHi = Int(floor(respBandHz.hi * step * Double(count)))
        guard kHi >= kLo, kLo >= 0 else { return nil }

        var maxPower = 0.0
        var sumPower = 0.0
        for k in kLo...kHi {
            let power = spectralPower(grid, bin: k)
            sumPower += power
            if power > maxPower { maxPower = power }
        }
        guard sumPower > 0 else { return nil }
        return maxPower / sumPower
    }

    /// Separate, opt-in V16 hypothesis. Split at every rejected beat and
    /// packet gap before resampling. Never reconstruct missing intervals.
    /// Hann changes the peakedness scale: compare as a new candidate only.
    static func shadowRespRegularity(_ beats: [(t: Double, rr: Double)]) -> Double? {
        guard beats.count >= minBeatsPerEpoch, beats.count <= 2048 else { return nil }
        var runs: [[(t: Double, rr: Double)]] = []
        var run: [(t: Double, rr: Double)] = []
        func flush() { if !run.isEmpty { runs.append(run); run.removeAll(keepingCapacity: true) } }
        for beat in beats {
            guard beat.t.isFinite, beat.rr.isFinite, (rrMinMS...rrMaxMS).contains(beat.rr) else {
                flush(); continue
            }
            if let previous = run.last,
               beat.t <= previous.t || floor(beat.t) - floor(previous.t) > 1 {
                flush()
            }
            run.append(beat)
        }
        flush()
        var eligible: [[(t: Double, rr: Double)]] = []
        for measured in runs {
            var clean: [(t: Double, rr: Double)] = []
            for i in measured.indices {
                let neighbors = measured[max(0, i - 2)...min(measured.count - 1, i + 2)].map(\.rr)
                let median = Stats.median(neighbors)
                if abs(measured[i].rr - median) <= 0.20 * median {
                    clean.append(measured[i])
                } else {
                    if !clean.isEmpty { eligible.append(clean); clean.removeAll(keepingCapacity: true) }
                }
            }
            if !clean.isEmpty { eligible.append(clean) }
        }
        for candidate in eligible.enumerated().sorted(by: {
            $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count
        }) {
            guard let first = candidate.element.first, let last = candidate.element.last,
                  last.t - first.t >= 60, last.t - first.t <= 210 else { continue }
            if let value = contiguousRespRegularity(candidate.element, hann: true), value.isFinite {
                return value
            }
        }
        return nil
    }

    static func shadowQuietWake(zVar: Double, localHRZ: Double) -> Double {
        let raw = 0.8 * zVar + 0.4 * localHRZ
        return localHRZ > 1.5 && zVar > 1 ? 0.5 * raw : min(0, raw)
    }

    /// Goertzel evaluates the same DFT bin with one cosine per frequency,
    /// rather than two transcendental calls per sample. This preserves the RSA
    /// feature while reducing the repeated work across thousands of epochs.
    static func spectralPower(_ values: [Double], bin: Int) -> Double {
        guard !values.isEmpty else { return 0 }
        let coefficient = 2 * cos(2 * Double.pi * Double(bin) / Double(values.count))
        var previous = 0.0
        var beforePrevious = 0.0
        for value in values {
            let next = value + coefficient * previous - beforePrevious
            beforePrevious = previous
            previous = next
        }
        return max(0, previous * previous + beforePrevious * beforePrevious
                   - coefficient * previous * beforePrevious)
    }

    // MARK: - Staging

    private static func zScorer(_ values: [Double?]) -> (Double?) -> Double {
        let present = values.compactMap { $0 }
        guard !present.isEmpty else { return { _ in 0 } }
        let mean = Stats.mean(present)
        let variance = present.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(present.count)
        let sd = variance > 0 ? sqrt(variance) : 1
        return { value in
            guard let value else { return 0 }
            return (value - mean) / sd
        }
    }

    /// Percentile rank of `value` among `sorted` (ascending).
    ///
    /// V1 (`midrank: false`) returns the upper bound: the share of values less
    /// than or equal to `value`. A tied group therefore takes its highest rank,
    /// so the flattest tied epochs receive the largest Deep gate penalty.
    /// `midrank: true` returns (values below + values at or below) / (2 n),
    /// which gives a tied group its centre rank.
    static func percentileRank(_ sorted: [Double], _ value: Double?, midrank: Bool = false) -> Double {
        guard let value, !sorted.isEmpty else { return 0.5 }
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] <= value { low = mid + 1 } else { high = mid }
        }
        guard midrank else { return Double(low) / Double(sorted.count) }
        var lowerBound = 0
        var upperBound = sorted.count
        while lowerBound < upperBound {
            let mid = (lowerBound + upperBound) / 2
            if sorted[mid] < value { lowerBound = mid + 1 } else { upperBound = mid }
        }
        return (Double(lowerBound) + Double(low)) / Double(2 * sorted.count)
    }

    /// Missing motion is unknown, not measured stillness. Partial edge epochs
    /// must meet the same proportional coverage gate as full epochs.
    static func observedMotionFraction(moving: Int, observed: Int, expected: Int) -> Double? {
        guard expected > 0, observed > 0, observed <= expected,
              moving >= 0, moving <= observed,
              Double(observed) / Double(expected) >= 0.8 else { return nil }
        return Double(moving) / Double(observed)
    }

    /// A measured active channel must not be overridden by another quiet or
    /// absent channel. The cardiac wake term is suppressed only with positive
    /// evidence of quiescence.
    static func motionQuiescent(moveFrac: Double?, jerkMax: Double, jerkScale: Double,
                                dynamicMotionFraction: Double?) -> Bool {
        guard moveFrac != nil || dynamicMotionFraction != nil else { return false }
        if let moveFrac, moveFrac > 0 { return false }
        if let dynamicMotionFraction, dynamicMotionFraction > 0 { return false }
        return jerkMax <= jerkScale * jerkFloorGateMult
    }

    private static func motionQuiescent(_ epoch: Epoch) -> Bool {
        motionQuiescent(moveFrac: epoch.moveFrac, jerkMax: epoch.jerkMax,
                        jerkScale: epoch.jerkScale, dynamicMotionFraction: epoch.dynamicMotionFraction)
    }

    static func remGuard(_ minutesSinceOnset: Double) -> Double {
        remLatencyPenalty * min(1, max(0, 1 - minutesSinceOnset / remLatencyMinutes))
    }

    static func deepGuard(_ minutesSinceOnset: Double) -> Double {
        deepLatencyPenalty * min(1, max(0, 1 - minutesSinceOnset / deepLatencyMinutes))
    }

    private static func cyclePrior(
        clock: Double, minutesSinceOnset: Double
    ) -> [SleepStage: Double] {
        [
            .deep: 1.2 * max(0, 1 - clock / 0.55),
            .rem: 0.60 * clock - remGuard(minutesSinceOnset),
            .light: 0,
            .wake: 0
        ]
    }

    /// Experimental changes redistribute only the available row mass. Invalid
    /// scales use the V1 row; even the largest finite scale cannot make a
    /// negative self-transition or a row with probability above one.
    static func transitionProbabilities(lightToDeepScale: Double = 1.0,
                                        deepToLightScale: Double = 1.0,
                                        lightToRemScale: Double = 1.0)
        -> [SleepStage: [SleepStage: Double]] {
        var table = transition
        // A neutral (or invalid) REM modifier must leave the existing
        // Light-to-Deep-only transition contract intact. In particular,
        // saturating the Deep transition cannot consume REM probability.
        let remScale = lightToRemScale.isFinite && lightToRemScale >= 0
            ? lightToRemScale : 1.0
        if remScale == 1.0 {
            if lightToDeepScale != 1.0, lightToDeepScale.isFinite, lightToDeepScale >= 0,
               var row = table[.light] {
                let base = row[.deep] ?? 0
                let available = base + (row[.light] ?? 0)
                let next = min(available, max(0, base * lightToDeepScale))
                row[.deep] = next
                row[.light] = available - next
                table[.light] = row
            }
        } else if var row = table[.light] {
            let baseDeep = row[.deep] ?? 0
            let baseRem = row[.rem] ?? 0
            let baseLight = row[.light] ?? 0
            let budget = baseDeep + baseRem + baseLight
            let nextDeep = (lightToDeepScale.isFinite && lightToDeepScale >= 0)
                ? max(0, baseDeep * lightToDeepScale) : baseDeep
            let nextRem = (lightToRemScale.isFinite && lightToRemScale >= 0)
                ? max(0, baseRem * lightToRemScale) : baseRem
            let outgoing = nextDeep + nextRem
            if outgoing > budget, outgoing > 0 {
                let scale = budget / outgoing
                row[.deep] = nextDeep * scale
                row[.rem] = nextRem * scale
                row[.light] = 0
            } else {
                row[.deep] = nextDeep
                row[.rem] = nextRem
                row[.light] = budget - outgoing
            }
            table[.light] = row
        }
        if deepToLightScale != 1.0, deepToLightScale.isFinite, deepToLightScale >= 0,
           var row = table[.deep] {
            let base = row[.light] ?? 0
            let available = base + (row[.deep] ?? 0)
            let next = min(available, max(0, base * deepToLightScale))
            row[.light] = next
            row[.deep] = available - next
            table[.deep] = row
        }
        return table
    }

    static func viterbi(_ emissions: [[SleepStage: Double]],
                       lightToDeepScale: Double = 1.0,
                       deepToLightScale: Double = 1.0,
                       lightToRemScale: Double = 1.0) -> [SleepStage] {
        guard !emissions.isEmpty else { return [] }
        let table = transitionProbabilities(lightToDeepScale: lightToDeepScale,
                                            deepToLightScale: deepToLightScale,
                                            lightToRemScale: lightToRemScale)
        var logTransition: [SleepStage: [SleepStage: Double]] = [:]
        for (source, row) in table {
            var logged: [SleepStage: Double] = [:]
            for (target, value) in row {
                logged[target] = log(max(value, 1e-9))
            }
            logTransition[source] = logged
        }

        var scores = emissions[0]
        var back: [[SleepStage: SleepStage]] = []
        for index in 1..<emissions.count {
            var newScores: [SleepStage: Double] = [:]
            var pointers: [SleepStage: SleepStage] = [:]
            for stage in stageOrder {
                var bestPrevious = stageOrder[0]
                var best = scores[bestPrevious]! + logTransition[bestPrevious]![stage]!
                for previous in stageOrder.dropFirst() {
                    let value = scores[previous]! + logTransition[previous]![stage]!
                    if value > best {
                        best = value
                        bestPrevious = previous
                    }
                }
                newScores[stage] = best + emissions[index][stage]!
                pointers[stage] = bestPrevious
            }
            scores = newScores
            back.append(pointers)
        }

        var last = stageOrder[0]
        var lastScore = scores[last]!
        for stage in stageOrder.dropFirst() where scores[stage]! > lastScore {
            lastScore = scores[stage]!
            last = stage
        }
        var path = [last]
        for pointers in back.reversed() {
            last = pointers[last]!
            path.append(last)
        }
        return Array(path.reversed())
    }

    private static func sustainedSleepOnset(_ labels: [SleepStage]) -> Int? {
        var run = 0
        for (index, label) in labels.enumerated() {
            if label == .wake {
                run = 0
                continue
            }
            run += 1
            if run >= onsetSustainedEpochs {
                return index - onsetSustainedEpochs + 1
            }
        }
        return nil
    }

    /// Resolve one latency origin for a night whose valid epochs were split by
    /// sensor gaps. Only the first valid run can establish the origin. A sustained
    /// non-Wake label at the beginning of a recording is ambiguous (quiet awake in
    /// bed can look like Light), so require an explicit modelled Wake before the
    /// candidate transition. If that evidence is absent,
    /// leave latency unanchored instead of treating the recording boundary as sleep.
    static func sessionSleepOnsetMinutes(
        provisionalRuns: [[SleepStage]], epochMinutes: [[Double]]
    ) -> Double? {
        guard let labels = provisionalRuns.first,
              let minutes = epochMinutes.first,
              labels.count == minutes.count,
              let onset = sustainedSleepOnset(labels),
              onset > 0,
              labels[..<onset].contains(.wake) else {
            return nil
        }
        return minutes[onset]
    }

    private static func labelsForValidRuns(_ epochs: [Epoch],
                                          evidence: inout [Int: StageDecisionEvidence]?,
                                          shadowV16: Bool, v2: V2Options?) -> [SleepStage?] {
        let population = epochs.filter { $0.hr != nil }
        var labels = [SleepStage?](repeating: nil, count: epochs.count)
        // HMM state restarts at each unclassified gap. A gapped session shares one
        // latency origin only when the first valid run contains a sustained,
        // modelled Wake-to-sleep transition; later runs never restart that clock.
        var runs: [Range<Int>] = []
        var index = 0
        while index < epochs.count {
            guard epochs[index].hr != nil else {
                index += 1
                continue
            }
            let first = index
            index += 1
            while index < epochs.count, epochs[index].hr != nil,
                  epochs[index - 1].end == epochs[index].start {
                index += 1
            }
            runs.append(first..<index)
        }

        let runEpochs = runs.map { Array(epochs[$0]) }
        let provisionalRuns = runEpochs.map {
            provisionalStages($0, population: population, shadowV16: shadowV16, v2: v2)
        }
        let sessionOnset: Double?
        if runs.count == 1 {
            // Preserve the established no-gap behavior. A single contiguous run
            // uses its original provisional onset and recording-start fallback.
            if let onset = sustainedSleepOnset(provisionalRuns[0]) {
                sessionOnset = runEpochs[0][onset].minutes
            } else {
                sessionOnset = runEpochs[0].first?.minutes
            }
        } else {
            sessionOnset = sessionSleepOnsetMinutes(
                provisionalRuns: provisionalRuns,
                epochMinutes: runEpochs.map { $0.map(\.minutes) }
            )
        }
        for (runIndex, range) in runs.enumerated() {
            let runLabels = stageEpochs(runEpochs[runIndex], population: population,
                                        onsetMinutes: sessionOnset, evidence: &evidence,
                                        shadowV16: shadowV16, v2: v2)
            for (offset, label) in runLabels.enumerated() { labels[range.lowerBound + offset] = label }
        }
        return labels
    }

    private static func provisionalStages(_ epochs: [Epoch], population: [Epoch],
                                          shadowV16: Bool, v2: V2Options?) -> [SleepStage] {
        let base = baseEmissions(epochs, population: population, shadowV16: shadowV16,
                                 v2: v2, wantDetails: false)
        return viterbi(base.emissions, lightToDeepScale: v2?.lightToDeepTransitionScale ?? 1.0,
                       deepToLightScale: v2?.deepToLightTransitionScale ?? 1.0,
                       lightToRemScale: v2?.lightToRemTransitionScale ?? 1.0)
    }

    private static func stageEpochs(
        _ epochs: [Epoch], population: [Epoch], onsetMinutes: Double?,
        evidence: inout [Int: StageDecisionEvidence]?, shadowV16: Bool, v2: V2Options?
    ) -> [SleepStage] {
        guard !epochs.isEmpty else { return [] }
        let base = baseEmissions(epochs, population: population, shadowV16: shadowV16,
                                 v2: v2, wantDetails: evidence != nil)
        var emissions = base.emissions
        let details = base.details
        let originalEmissions = evidence == nil ? nil : emissions
        let deepGuardOn = v2?.deepLatencyGuardEnabled ?? true
        if let onsetMinutes {
            for index in epochs.indices {
                let sinceOnset = epochs[index].minutes - onsetMinutes
                emissions[index][.rem] = (emissions[index][.rem] ?? 0) - remGuard(sinceOnset)
                if deepGuardOn {
                    emissions[index][.deep] = (emissions[index][.deep] ?? 0) - deepGuard(sinceOnset)
                }
            }
        }
        var labels = viterbi(emissions, lightToDeepScale: v2?.lightToDeepTransitionScale ?? 1.0,
                             deepToLightScale: v2?.deepToLightTransitionScale ?? 1.0,
                             lightToRemScale: v2?.lightToRemTransitionScale ?? 1.0)
        if let originalEmissions {
            func winner(_ scores: [SleepStage: Double]) -> SleepStage {
                stageOrder.max { (scores[$0] ?? -.infinity) < (scores[$1] ?? -.infinity) } ?? .light
            }
            for index in epochs.indices {
                let epoch = epochs[index]
                let sinceOnset = onsetMinutes.map { epoch.minutes - $0 }
                var item = StageDecisionEvidence(
                    startUnix: epoch.start, endUnixExclusive: epoch.end,
                    localWinnerBeforeGuard: winner(originalEmissions[index]),
                    localWinnerAfterGuard: winner(emissions[index]),
                    sequenceWinner: labels[index], finalStage: labels[index],
                    deepEmission: emissions[index][.deep] ?? 0,
                    remEmission: emissions[index][.rem] ?? 0,
                    deepLatencyPenalty: deepGuardOn ? (sinceOnset.map { deepGuard($0) } ?? 0) : 0,
                    remLatencyPenalty: sinceOnset.map { remGuard($0) } ?? 0,
                    respiratoryFeaturePresent: epoch.respReg != nil)
                item.hr = epoch.hr
                item.hrVar = epoch.hrVar
                item.hrFlat11 = epoch.hrFlat11
                item.moveFrac = epoch.moveFrac
                item.dynamicMotionFraction = epoch.dynamicMotionFraction
                item.jerkMax = epoch.jerkMax
                item.respReg = epoch.respReg
                item.rmssd = epoch.rmssd
                item.sdnn = epoch.sdnn
                item.rrPairs = epoch.rrPairs
                item.rrEligibleAdjacentPairs = epoch.rrEligibleAdjacentPairs
                item.rrAdjacentPairRetention = epoch.rrAdjacentPairRetention
                item.nnBeats = epoch.nnBeats
                item.rrArtifactFraction = epoch.rrArtifactFraction
                item.nnCoverage = epoch.nnCoverage
                item.nnCoverageRaw = epoch.nnCoverageRaw
                item.nnOverDelivery = epoch.nnOverDelivery
                item.clock = epoch.clock
                item.lightEmission = emissions[index][.light] ?? 0
                item.wakeEmission = emissions[index][.wake] ?? 0
                let ranked = stageOrder.map { emissions[index][$0] ?? -.infinity }.sorted(by: >)
                item.localMargin = ranked.count >= 2 ? ranked[0] - ranked[1] : 0
                item.v2Enabled = v2 != nil
                if index < details.count {
                    let detail = details[index]
                    item.localHRZ = detail.localHRZ
                    item.robustHRZ = detail.robustHRZ
                    item.flatPercentile = detail.flatPercentile
                    item.deepGatePenalty = detail.gatePenalty
                    item.zVar = detail.zVar
                    item.zMove = detail.zMove
                    item.cycleDeepPrior = detail.cycleDeepPrior
                    item.cycleRemPrior = detail.cycleRemPrior
                    item.v2DeepHRTerm = detail.hrTerm
                    item.v2DeepRMSSDTerm = detail.rmssdTerm
                    item.missingFeatures = detail.missing
                }
                evidence?[epoch.start] = item
            }
        }
        if let onsetMinutes, onsetMinutes > epochs[0].minutes {
            for index in epochs.indices where epochs[index].minutes < onsetMinutes {
                labels[index] = .wake
            }
        }
        return labels
    }

    private static func localHRZScores(_ epochs: [Epoch], radiusEpochs: Int = 90) -> [Double] {
        let n = epochs.count
        let radiusSeconds = radiusEpochs * epochS
        var out = [Double](repeating: 0, count: n)
        var lo = 0
        var hi = 0
        for index in 0..<n {
            guard let hr = epochs[index].hr else { continue }
            let tMin = epochs[index].start - radiusSeconds
            let tMax = epochs[index].start + radiusSeconds
            while lo < n && epochs[lo].start < tMin {
                lo += 1
            }
            while hi < n && epochs[hi].start < tMax {
                hi += 1
            }
            let window = epochs[lo..<hi].compactMap(\.hr)
            guard !window.isEmpty else { continue }
            let median = Stats.median(window)
            let variance = window.reduce(0.0) { $0 + ($1 - median) * ($1 - median) } / Double(window.count)
            let sd = max(1.0, sqrt(variance))
            out[index] = (hr - median) / sd
        }
        return out
    }

    /// Robust night centre/scale for HR level, optionally blended with a
    /// bounded personal baseline. Returns nil with too little data.
    private static func robustHRReference(_ population: [Epoch], baseline: V2Options.PersonalHRBaseline?)
        -> (center: Double, scale: Double)? {
        let hrs = population.compactMap(\.hr)
        guard hrs.count >= 20 else { return nil }
        let median = Stats.median(hrs)
        let mad = Stats.median(hrs.map { abs($0 - median) })
        var center = median
        var scale = max(2.0, 1.4826 * mad)
        if let baseline, baseline.nights >= 5, baseline.medianHR.isFinite,
           baseline.madHR.isFinite, baseline.madHR >= 0 {
            let weight = min(0.5, Double(baseline.nights) / 28.0)
            center = (1 - weight) * median + weight * baseline.medianHR
            scale = max(2.0, (1 - weight) * 1.4826 * mad + weight * 1.4826 * baseline.madHR)
        }
        return (center, scale)
    }

    private static func qualifiedRMSSD(_ epoch: Epoch, _ options: V2Options) -> Double? {
        guard let value = epoch.rmssd, value.isFinite,
              epoch.rrPairs >= options.minRMSSDPairs,
              let artifact = epoch.rrArtifactFraction,
              artifact <= options.maxRRArtifactFraction else { return nil }
        if options.minNNCoverage > 0 {
            guard let coverage = epoch.nnCoverage, coverage >= options.minNNCoverage else { return nil }
        }
        return value
    }

    private static func effectiveQuiescent(_ epoch: Epoch, _ options: V2Options?) -> Bool {
        if let mm = options?.multimodalEpochsByStart?[epoch.start], mm.hasMotionArtifact {
            return false
        }
        return motionQuiescent(epoch)
    }

    /// RMSSD that may score Deep: quality-qualified and, when requested, measured
    /// during positively-evidenced motion quiescence. The same gate defines the
    /// z-score population so excluded epochs cannot skew the night's reference.
    private static func gatedRMSSD(_ epoch: Epoch, _ options: V2Options) -> Double? {
        guard let value = qualifiedRMSSD(epoch, options) else { return nil }
        if options.rmssdRequiresQuiescence && !effectiveQuiescent(epoch, options) { return nil }
        return value
    }

    private static func qualifiedAutonomicLogRatio(_ epoch: Epoch, _ options: V2Options) -> Double? {
        guard let rmssd = gatedRMSSD(epoch, options), rmssd > 0,
              let sdnn = epoch.sdnn, sdnn.isFinite, sdnn > 0 else { return nil }
        let ratio = log(sdnn / rmssd)
        return ratio.isFinite ? ratio : nil
    }

    private static func corroboratedQuietWakeV4(
        rawAwakeCardiac: Double,
        zVar: Double,
        localHRZ: Double,
        robustHRZ: Double?
    ) -> Double {
        let rz = robustHRZ ?? 0
        if rz > 1.4 && zVar > 0.5 {
            return min(2.0, 0.8 * rz + 0.5 * zVar)
        }
        if localHRZ > 1.4 && zVar > 0.8 {
            return min(1.8, 0.5 * localHRZ + 0.6 * zVar)
        }
        return min(0, rawAwakeCardiac)
    }

    private static func corroboratedQuietWake(
        rawAwakeCardiac: Double,
        zVar: Double,
        localHRZ: Double,
        robustHRZ: Double?
    ) -> Double {
        let rz = robustHRZ ?? 0
        if (localHRZ > 1.25 && zVar > 0.75) || (rz > 1.8 && zVar > 0.25) {
            let positive = max(rawAwakeCardiac, 0.45 * rz + 0.45 * max(0, zVar))
            return min(1.8, 0.65 * positive)
        }
        return min(0, rawAwakeCardiac)
    }

    private static func baseEmissions(_ epochs: [Epoch], population: [Epoch], shadowV16: Bool,
                                      v2: V2Options?, wantDetails: Bool)
        -> (emissions: [[SleepStage: Double]], details: [EmissionDetail]) {
        guard !epochs.isEmpty else { return ([], []) }
        let localHRZ = localHRZScores(epochs)
        let zVar = zScorer(population.map { $0.hrVar })
        let zMove = zScorer(population.map(\.moveFrac))
        let zResp = zScorer(population.map { $0.respReg })
        let flatSorted = population.compactMap { $0.hrFlat11 }.sorted()
        let midrank = v2?.midrankFlatnessRank ?? false
        let hrReference = v2 == nil ? nil : robustHRReference(population, baseline: v2?.personalBaseline)
        let zRMSSD: ((Double?) -> Double)? = v2.map { options in
            zScorer(population.map { gatedRMSSD($0, options) })
        }
        let zAutonomicRatio: ((Double?) -> Double)? = v2.flatMap { options in
            guard options.autonomicRatioWeight > 0 else { return nil }
            return zScorer(population.map { qualifiedAutonomicLogRatio($0, options) })
        }

        var emissions: [[SleepStage: Double]] = []
        var details: [EmissionDetail] = []
        for (index, epoch) in epochs.enumerated() {
            let lhr = localHRZ[index]
            let zv = zVar(epoch.hrVar)
            let quiescent = effectiveQuiescent(epoch, v2)
            let rawRobustHRZ: Double? = {
                guard let reference = hrReference, let hr = epoch.hr else { return nil }
                return (hr - reference.center) / reference.scale
            }()
            var gate = deepGateSlope
                * max(0, percentileRank(flatSorted, epoch.hrFlat11, midrank: midrank) - deepGateThreshold)
            if let v2 {
                if epoch.hrFlat11 == nil && v2.missingFlatnessNeutral { gate = 0 }
                gate *= v2.flatnessGateScale
            }
            var awakeCardiac = 0.8 * zv + 0.4 * lhr
            if quiescent && !(v2?.quietWakeCardiacUnclipped ?? false) {
                if shadowV16 {
                    awakeCardiac = shadowQuietWake(zVar: zv, localHRZ: lhr)
                } else if v2?.quietWakeCorroboratedV4 == true {
                    awakeCardiac = corroboratedQuietWakeV4(
                        rawAwakeCardiac: awakeCardiac,
                        zVar: zv,
                        localHRZ: lhr,
                        robustHRZ: rawRobustHRZ
                    )
                } else if v2?.quietWakeCorroborated == true {
                    awakeCardiac = corroboratedQuietWake(
                        rawAwakeCardiac: awakeCardiac,
                        zVar: zv,
                        localHRZ: lhr,
                        robustHRZ: rawRobustHRZ
                    )
                } else {
                    awakeCardiac = min(0, awakeCardiac)
                }
            }
            var emission: [SleepStage: Double] = [
                .deep: -1.1 * zv - 0.5 * zMove(epoch.moveFrac)
                    - gate + baseLogPrior[.deep]!,
                .rem: 0.6 * zv - 0.6 * zMove(epoch.moveFrac)
                    + 0.4 * lhr + baseLogPrior[.rem]!,
                .light: baseLogPrior[.light]!,
                .wake: zMove(epoch.moveFrac) + awakeCardiac + baseLogPrior[.wake]!
            ]
            // Pass 1 keeps the latency guards disabled; pass 2 re-adds them
            // from the onset that first pass finds.
            var prior = cyclePrior(clock: epoch.clock, minutesSinceOnset: .infinity)
            if v2?.remClockPriorEnabled == false {
                prior[.rem] = 0
            } else if let scale = v2?.remClockPriorScale, scale != 1.0 {
                prior[.rem] = (prior[.rem] ?? 0) * scale
            }
            for stage in stageOrder {
                emission[stage]! += prior[stage]!
            }
            let v18JerkTriggered = epoch.jerkMax > epoch.jerkScale * jerkFloorGateMult
            if v18JerkTriggered {
                emission[.wake]! += motionGateBoost
            } else if let mm = v2?.multimodalEpochsByStart?[epoch.start],
                      mm.hasMotionArtifact,
                      (epoch.dynamicMotionFraction ?? 0) < 0.25 {
                emission[.wake]! += motionGateBoost
            }
            // Only substantial, sustained measured acceleration adds wake
            // evidence; ordinary wrist micro-motion must not erase REM/Deep.
            if (epoch.dynamicMotionFraction ?? 0) >= 0.25 {
                emission[.wake]! += motionGateBoost * 3
            }
            if let resp = epoch.respReg {
                let value = zResp(resp)
                emission[.deep]! += respWeight * value
                emission[.rem]! -= respWeight * value
            }

            var detail = EmissionDetail()
            if let v2 {
                emission[.deep]! += v2.deepPriorOffset
                // Relative-HR evidence needs positive evidence of quiescence;
                // a missing or active motion channel contributes nothing.
                if v2.robustHRDeepWeight != 0, let rawZ = rawRobustHRZ, quiescent {
                    let z = min(3, max(-3, rawZ))
                    detail.robustHRZ = z
                    detail.hrTerm = -v2.robustHRDeepWeight * z
                    emission[.deep]! += detail.hrTerm
                } else if let rawZ = rawRobustHRZ {
                    detail.robustHRZ = min(3, max(-3, rawZ))
                }
                if v2.rmssdDeepWeight != 0, let zRMSSD, let value = gatedRMSSD(epoch, v2) {
                    detail.rmssdTerm = v2.rmssdDeepWeight * min(3, max(-3, zRMSSD(value)))
                    emission[.deep]! += detail.rmssdTerm
                }
                if v2.autonomicRatioWeight > 0, let zAutonomicRatio,
                   let logRatio = qualifiedAutonomicLogRatio(epoch, v2) {
                    let zr = min(3, max(-3, zAutonomicRatio(logRatio)))
                    emission[.rem]! += v2.autonomicRatioWeight * zr
                    emission[.deep]! -= (2.0 / 3.0) * v2.autonomicRatioWeight * zr
                }
            }
            emissions.append(emission)

            if wantDetails {
                detail.localHRZ = lhr
                detail.flatPercentile = epoch.hrFlat11 == nil
                    ? nil : percentileRank(flatSorted, epoch.hrFlat11, midrank: midrank)
                detail.gatePenalty = gate
                detail.zVar = zVar(epoch.hrVar)
                detail.zMove = zMove(epoch.moveFrac)
                detail.cycleDeepPrior = prior[.deep] ?? 0
                detail.cycleRemPrior = prior[.rem] ?? 0
                if epoch.hrVar == nil { detail.missing.append("hr_var") }
                if epoch.hrFlat11 == nil { detail.missing.append("hr_flat11") }
                if epoch.moveFrac == nil { detail.missing.append("gravity_motion") }
                if epoch.dynamicMotionFraction == nil { detail.missing.append("dynamic_accel") }
                if epoch.respReg == nil { detail.missing.append("resp_regularity") }
                if let v2, gatedRMSSD(epoch, v2) == nil { detail.missing.append("rmssd_qualified") }
                details.append(detail)
            }
        }

        return (emissions, details)
    }

    // MARK: - Carbon Shadow Multimodal Feature Handoff

    /// Production-ready per-epoch feature bundle aligned to exact 30s boundaries
    /// for Carbon's sleep-classification work. Shadow-only until native replay
    /// promotes specific stage weights; existing `SleepStager.stage` stays intact.
    struct MultimodalEpochInput: Equatable, Codable {
        let epochIndex: Int
        let startUnix: Int
        let endUnixExclusive: Int
        let meanHRBPM: Double?
        let rrIntervalCount: Int
        let wearConfirmedFraction: Double?
        let v21MovementIntensityG: Double?
        let v21AngularVelocityDPS: Double?
        let v22MovementG: Double?
        let v21PostureTiltDeltaG: Double?
        let opticalSignalQuality: Double?
        let opticalRespiratoryRPM: Double?
        let isMotionQuiescent: Bool
        let hasMotionArtifact: Bool
        let quietWakeScore: Double?
        let remSupportScore: Double?
        let nremSupportScore: Double?
    }

    struct MultimodalFeatureReport: Equatable, Codable {
        let isShadowOnly: Bool
        let deviceID: String
        let archiveRevision: Int
        let sleepSessionID: String
        let startUnix: Int
        let endUnixExclusive: Int
        let totalEpochs: Int
        let epochsWithV21IMU: Int
        let epochsWithV22Motion: Int
        let epochsWithOpticalQuality: Int
        let epochsWithOpticalRespiration: Int
        let distinctOpticalRespiratoryBursts: Int
        let quiescentEpochCount: Int
        let quietWakeCandidateCount: Int
        let epochs: [MultimodalEpochInput]
    }

    static func evaluateMultimodalShadow(
        provider: PhysiologicalFeatureProvider.Snapshot,
        deviceID: String,
        session: SleepSession,
        minArchiveRevision: Int = 0
    ) -> MultimodalFeatureReport? {
        guard provider.isAuthorized(expectedDeviceID: deviceID, minArchiveRevision: minArchiveRevision),
              provider.clockReliable,
              session.endUnix > session.startUnix else {
            return nil
        }
        var queried: [PhysiologicalFeatureProvider.SleepEpochFeatureQuery] = []
        // Align epoch boundaries to the exact 30-second absolute grid used by
        // `SleepStager.features` so non-multiple-of-30 sleep onsets (e.g. 23:51:36)
        // align 1-to-1 with `SleepStager.stage`.
        let gridStart = session.startUnix - ((session.startUnix % epochS + epochS) % epochS)
        var gridCursor = gridStart
        while gridCursor < session.endUnix {
            let epochStart = max(session.startUnix, gridCursor)
            let epochEnd = min(session.endUnix, gridCursor + epochS)
            if epochEnd > epochStart {
                let q = provider.querySleepEpoch(
                    expectedDeviceID: deviceID,
                    sleepSessionID: session.lifecycleID,
                    epochStartUnix: epochStart,
                    epochEndUnixExclusive: epochEnd,
                    minArchiveRevision: minArchiveRevision
                )
                if q.staleOrMismatched { return nil }
                queried.append(q)
            }
            gridCursor += epochS
        }
        guard !queried.isEmpty else { return nil }
        let hrPopulation = queried.compactMap { $0.hrBPM.value }
        let sessionMedianHR = hrPopulation.isEmpty ? nil : Stats.median(hrPopulation)

        // Precompute V18 motion jerks and dynamic accel per epoch so V18-only or
        // V18+V26 nights retain measured quiescence when V21/V22 are absent, while
        // V21/V22 high-frequency motion vetoes false 1 Hz quiescence when present.
        var allV18Jerks: [Double] = []
        var epochV18Jerks: [[Double]] = []
        var epochV18DynFracs: [Double?] = []
        epochV18Jerks.reserveCapacity(queried.count)
        epochV18DynFracs.reserveCapacity(queried.count)
        for q in queried {
            let spanS = q.endUnixExclusive - q.startUnix
            var dynVals: [Double] = []
            var jerks: [Double] = []
            for u in q.startUnix..<q.endUnixExclusive {
                if let sample = provider.v18ByUnix[u], sample.wearing,
                   (35...220).contains(sample.heartRate) {
                    if let d = sample.dynamicAccelG, d.isFinite, d >= 0 {
                        dynVals.append(d)
                    }
                    if u > q.startUnix,
                       let prev = provider.v18ByUnix[u - 1], prev.wearing,
                       (35...220).contains(prev.heartRate),
                       let a = finiteGravity(prev),
                       let b = finiteGravity(sample) {
                        let dx = a.0 - b.0, dy = a.1 - b.1, dz = a.2 - b.2
                        let j = (dx * dx + dy * dy + dz * dz).squareRoot()
                        if j.isFinite { jerks.append(j) }
                    }
                }
            }
            allV18Jerks.append(contentsOf: jerks)
            epochV18Jerks.append(jerks)
            epochV18DynFracs.append(observedMotionFraction(
                moving: dynVals.filter { $0 >= 0.12 }.count,
                observed: dynVals.count, expected: spanS))
        }
        let v18JerkScale = max(1e-6, allV18Jerks.isEmpty ? 1e-6 : Stats.median(allV18Jerks))
        let v18MoveThresh = v18JerkScale * jerkFloorMoveMult

        var previousGravityZ: Double?
        var epochs: [MultimodalEpochInput] = []
        epochs.reserveCapacity(queried.count)
        var imuCount = 0
        var v22Count = 0
        var optQualCount = 0
        var optRespCount = 0
        var seenBurstIDs = Set<String>()
        var quiescentCount = 0
        var quietWakeCount = 0

        for (index, q) in queried.enumerated() {
            let imuMeanG = q.imuMovementIntensityG.value
            let imuGyro = q.imuAngularVelocityDPS.value
            let v22G = q.v22MovementG.value
            if imuMeanG != nil { imuCount += 1 }
            if v22G != nil { v22Count += 1 }
            if q.opticalSignalQuality.value != nil { optQualCount += 1 }
            if q.opticalRespiratoryRPM.value != nil { optRespCount += 1 }
            for u in q.overlappingV20BurstEndUnix { seenBurstIDs.insert("v20:\(u)") }
            for u in q.overlappingV26BurstEndUnix { seenBurstIDs.insert("v26:\(u)") }

            // Compute posture/orientation delta from epoch median V21 gravity-Z if present.
            let midUnix = q.startUnix..<q.endUnixExclusive
            let zValues = midUnix.compactMap { unix -> Double? in
                guard let row = provider.imuByUnix[unix], !row.hasConflictingFrames else { return nil }
                return row.meanGravityZG
            }
            let meanZ = zValues.isEmpty ? nil : Stats.mean(zValues)
            let tiltDelta: Double? = {
                guard let meanZ else { return nil }
                defer { previousGravityZ = meanZ }
                guard let prev = previousGravityZ else { return nil }
                return abs(meanZ - prev)
            }()

            let v18Jerks = epochV18Jerks[index]
            let v18JerkMax = v18Jerks.max() ?? 0
            let v18MoveFrac = observedMotionFraction(
                moving: v18Jerks.filter { $0 > v18MoveThresh }.count,
                observed: v18Jerks.count, expected: q.endUnixExclusive - q.startUnix - 1)
            let v18DynFrac = epochV18DynFracs[index]
            let v18Measured = (v18MoveFrac != nil || v18DynFrac != nil)
            let v18Artifact = (v18DynFrac ?? 0) >= 0.25
                || (v18MoveFrac ?? 0) >= 0.20
                || (v18Measured && v18JerkMax > v18JerkScale * jerkFloorGateMult)
            let v18Quiescent = v18Measured
                && (v18MoveFrac ?? 0) == 0
                && (v18DynFrac ?? 0) == 0
                && v18JerkMax <= v18JerkScale * jerkFloorGateMult

            let highFreqMeasured = (imuMeanG != nil || v22G != nil)
            let highFreqArtifact = (imuMeanG ?? 0) > 0.08 || (v22G ?? 0) > 0.08 || (imuGyro ?? 0) > 25.0
            let highFreqQuiescent = highFreqMeasured
                && !highFreqArtifact
                && (imuMeanG ?? 0) <= 0.025
                && (v22G ?? 0) <= 0.025
                && (imuGyro ?? 0) <= 12.0

            let hasArtifact = highFreqArtifact || v18Artifact
            let isQuiescent = !hasArtifact && (highFreqMeasured
                ? (highFreqQuiescent && (!v18Measured || v18Quiescent))
                : v18Quiescent)
            if isQuiescent { quiescentCount += 1 }

            let wearOk = (q.wearConfirmedFraction.value ?? 0) >= 0.8
            let hrElevation = (q.hrBPM.value != nil && sessionMedianHR != nil)
                ? (q.hrBPM.value! - sessionMedianHR!) : nil

            // Shadow quiet-awake discrimination: positive only with measured wear + quiescence + sustained cardiac elevation.
            let quietWakeScore: Double? = {
                guard wearOk, isQuiescent, let hrElevation else { return nil }
                let score = max(0, (hrElevation - 6.0) / 10.0)
                if score >= 0.5 { quietWakeCount += 1 }
                return score
            }()

            let remSupport: Double? = {
                guard wearOk, !hasArtifact, let hrElevation else { return nil }
                let respBoost = q.opticalRespiratoryRPM.value != nil ? 0.25 : 0.0
                return isQuiescent ? (0.4 * max(0, hrElevation / 8.0) + respBoost) : nil
            }()

            let nremSupport: Double? = {
                guard wearOk, isQuiescent, let hrElevation else { return nil }
                let optQualityBoost = (q.opticalSignalQuality.value ?? 0) >= 0.8 ? 0.2 : 0.0
                return (hrElevation <= 1.0 ? 0.6 : 0.1) + optQualityBoost
            }()

            epochs.append(MultimodalEpochInput(
                epochIndex: index,
                startUnix: q.startUnix,
                endUnixExclusive: q.endUnixExclusive,
                meanHRBPM: q.hrBPM.value,
                rrIntervalCount: q.rrMS.value?.count ?? 0,
                wearConfirmedFraction: q.wearConfirmedFraction.value,
                v21MovementIntensityG: imuMeanG,
                v21AngularVelocityDPS: imuGyro,
                v22MovementG: v22G,
                v21PostureTiltDeltaG: tiltDelta,
                opticalSignalQuality: q.opticalSignalQuality.value,
                opticalRespiratoryRPM: q.opticalRespiratoryRPM.value,
                isMotionQuiescent: isQuiescent,
                hasMotionArtifact: hasArtifact,
                quietWakeScore: quietWakeScore,
                remSupportScore: remSupport,
                nremSupportScore: nremSupport
            ))
        }

        return MultimodalFeatureReport(
            isShadowOnly: true,
            deviceID: deviceID,
            archiveRevision: provider.archiveRevision,
            sleepSessionID: session.lifecycleID,
            startUnix: session.startUnix,
            endUnixExclusive: session.endUnix,
            totalEpochs: epochs.count,
            epochsWithV21IMU: imuCount,
            epochsWithV22Motion: v22Count,
            epochsWithOpticalQuality: optQualCount,
            epochsWithOpticalRespiration: optRespCount,
            distinctOpticalRespiratoryBursts: seenBurstIDs.count,
            quiescentEpochCount: quiescentCount,
            quietWakeCandidateCount: quietWakeCount,
            epochs: epochs
        )
    }
}

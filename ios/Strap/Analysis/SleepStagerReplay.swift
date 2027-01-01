import Foundation

/// V1 versus V2 shadow comparison over ONE canonical set of samples and ONE
/// sleep window. Diagnostic and replay use only: nothing here publishes a
/// result, touches caches, or changes Recovery/HRV. Comparisons against a
/// consumer-wearable reference are agreement, not PSG accuracy.
enum SleepStagerReplay {
    struct Variant {
        let name: String
        let shadowV16: Bool
        let v2: SleepStager.V2Options?
    }

    /// V16 shadow plus every one-factor ablation and the combined candidate.
    static var standardVariants: [Variant] {
        [Variant(name: "v16_shadow", shadowV16: true, v2: nil)]
            + SleepStager.V2Options.ablations.map {
                Variant(name: $0.name, shadowV16: false, v2: $0.options)
            }
    }

    struct Summary: Equatable {
        let deepMinutes: Double
        let lightMinutes: Double
        let remMinutes: Double
        let wakeMinutes: Double
        /// Window time with no stage label (low HR coverage / gaps). Never Awake.
        let unclassifiedMinutes: Double
        let windowMinutes: Double
        let transitions: Int
        let validEpochs: Int
        var totalSleepMinutes: Double { deepMinutes + lightMinutes + remMinutes }
        var restorativeMinutes: Double { deepMinutes + remMinutes }
    }

    struct Result {
        let name: String
        let staging: SleepStaging
        let summary: Summary
        let trace: [SleepStager.StageDecisionEvidence]
        let latencyMilliseconds: Double
        let conservationHolds: Bool
        /// Fraction of epochs present in both traces whose final stage matches V1.
        let epochAgreementWithV1: Double?
    }

    struct Comparison {
        let v1: Result
        let variants: [Result]
        /// The all-defaults V2 variant must be identical to production V1.
        var defaultsReproduceV1: Bool {
            guard let first = variants.first(where: { $0.name == "v2_defaults_equal_v1" }) else { return false }
            return first.staging == v1.staging
        }
        var allResults: [Result] { [v1] + variants }
    }

    static func summarize(_ staging: SleepStaging, period: SleepPeriod) -> Summary {
        let window = max(0, Double(period.endUnix + 1 - period.startUnix) / 60)
        let ordered = staging.segments.sorted { $0.startUnix < $1.startUnix }
        var transitions = 0
        if ordered.count > 1 {
            for index in 1..<ordered.count
                where ordered[index].startUnix == ordered[index - 1].endUnix
                    && ordered[index].stage != ordered[index - 1].stage {
                transitions += 1
            }
        }
        let labelled = staging.deepMinutes + staging.lightMinutes + staging.remMinutes + staging.wakeMinutes
        return Summary(
            deepMinutes: staging.deepMinutes, lightMinutes: staging.lightMinutes,
            remMinutes: staging.remMinutes, wakeMinutes: staging.wakeMinutes,
            unclassifiedMinutes: max(0, window - labelled), windowMinutes: window,
            transitions: transitions, validEpochs: staging.epochs)
    }

    /// Segments must lie inside the window, never overlap, and their per-stage
    /// seconds must equal the reported stage minutes. With unclassified time this
    /// makes Awake+Light+Deep+REM+Unclassified equal the window by construction.
    static func conservationHolds(_ staging: SleepStaging, period: SleepPeriod) -> Bool {
        let lower = period.startUnix
        let upper = period.endUnix + 1
        var cursor = lower
        var seconds: [SleepStage: Int] = [:]
        for segment in staging.segments.sorted(by: { $0.startUnix < $1.startUnix }) {
            guard segment.startUnix >= cursor, segment.endUnix > segment.startUnix,
                  segment.endUnix <= upper else { return false }
            cursor = segment.endUnix
            seconds[segment.stage, default: 0] += segment.endUnix - segment.startUnix
        }
        func matches(_ stage: SleepStage, _ minutes: Double) -> Bool {
            abs(Double(seconds[stage] ?? 0) / 60 - minutes) < 1e-6
        }
        return matches(.deep, staging.deepMinutes) && matches(.light, staging.lightMinutes)
            && matches(.rem, staging.remMinutes) && matches(.wake, staging.wakeMinutes)
    }

    private static func execute(name: String, samples: [V18Sample], period: SleepPeriod,
                                shadowV16: Bool, v2: SleepStager.V2Options?,
                                v1Final: [Int: SleepStage]?) -> Result {
        var trace: [SleepStager.StageDecisionEvidence] = []
        let began = DispatchTime.now().uptimeNanoseconds
        let staging = SleepStager.stage(samples: samples, period: period,
                                        decisionSink: { trace = $0 },
                                        shadowV16: shadowV16, v2: v2)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
        var agreement: Double?
        if let v1Final {
            var common = 0
            var same = 0
            for row in trace {
                guard let reference = v1Final[row.startUnix] else { continue }
                common += 1
                if reference == row.finalStage { same += 1 }
            }
            agreement = common > 0 ? Double(same) / Double(common) : nil
        }
        return Result(name: name, staging: staging, summary: summarize(staging, period: period),
                      trace: trace, latencyMilliseconds: elapsed,
                      conservationHolds: conservationHolds(staging, period: period),
                      epochAgreementWithV1: agreement)
    }

    static func run(samples: [V18Sample], period: SleepPeriod,
                    variants: [Variant] = SleepStagerReplay.standardVariants) -> Comparison {
        let v1 = execute(name: "v1_production", samples: samples, period: period,
                         shadowV16: false, v2: nil, v1Final: nil)
        var v1Final: [Int: SleepStage] = [:]
        for row in v1.trace { v1Final[row.startUnix] = row.finalStage }
        let results = variants.map {
            execute(name: $0.name, samples: samples, period: period,
                    shadowV16: $0.shadowV16, v2: $0.v2, v1Final: v1Final)
        }
        return Comparison(v1: v1, variants: results)
    }

    // MARK: - Reference comparison (consumer-wearable agreement, not PSG)

    struct Reference: Equatable {
        var deep: Double?
        var light: Double?
        var rem: Double?
        var wake: Double?
    }

    /// Signed error in minutes, candidate minus reference. Keys exist only when
    /// every reference input they need was supplied.
    static func signedErrors(_ summary: Summary, reference: Reference) -> [String: Double] {
        var out: [String: Double] = [:]
        if let value = reference.deep { out["deep"] = summary.deepMinutes - value }
        if let value = reference.light { out["light"] = summary.lightMinutes - value }
        if let value = reference.rem { out["rem"] = summary.remMinutes - value }
        if let value = reference.wake { out["wake"] = summary.wakeMinutes - value }
        if let deep = reference.deep, let rem = reference.rem {
            out["restorative"] = summary.restorativeMinutes - (deep + rem)
        }
        if let deep = reference.deep, let light = reference.light, let rem = reference.rem {
            out["total_sleep"] = summary.totalSleepMinutes - (deep + light + rem)
        }
        return out
    }

    struct MetricAggregate: Equatable {
        let nights: Int
        let meanAbsoluteError: Double
        let medianAbsoluteError: Double
        let signedBias: Double
        let worstAbsoluteError: Double
    }

    static func aggregate(_ nights: [[String: Double]]) -> [String: MetricAggregate] {
        var keys = Set<String>()
        for night in nights { keys.formUnion(night.keys) }
        var out: [String: MetricAggregate] = [:]
        for key in keys {
            let values = nights.compactMap { $0[key] }
            guard !values.isEmpty else { continue }
            let absolute = values.map { abs($0) }.sorted()
            let middle = absolute.count / 2
            let median = absolute.count % 2 == 1
                ? absolute[middle] : (absolute[middle - 1] + absolute[middle]) / 2
            out[key] = MetricAggregate(
                nights: values.count,
                meanAbsoluteError: absolute.reduce(0, +) / Double(absolute.count),
                medianAbsoluteError: median,
                signedBias: values.reduce(0, +) / Double(values.count),
                worstAbsoluteError: absolute.last ?? 0)
        }
        return out
    }

    // MARK: - Multi-night ablation aggregation

    /// Signed errors for one night, keyed by variant name then metric.
    static func variantErrors(_ comparison: Comparison, reference: Reference)
        -> [String: [String: Double]] {
        var out: [String: [String: Double]] = [:]
        for result in comparison.allResults {
            out[result.name] = signedErrors(result.summary, reference: reference)
        }
        return out
    }

    /// Aggregate per-variant errors across independent nights. Only an
    /// aggregate over several nights is evidence; one night is an anecdote.
    static func ablationAggregateCSV(nights: [[String: [String: Double]]]) -> String {
        var variants = Set<String>()
        for night in nights { variants.formUnion(night.keys) }
        var lines = ["variant,metric,nights,mean_abs_error_min,median_abs_error_min,signed_bias_min,worst_abs_error_min"]
        for variant in variants.sorted() {
            let aggregated = aggregate(nights.compactMap { $0[variant] })
            for metric in aggregated.keys.sorted() {
                guard let item = aggregated[metric] else { continue }
                lines.append([
                    field(variant), metric, String(item.nights), number(item.meanAbsoluteError),
                    number(item.medianAbsoluteError), number(item.signedBias),
                    number(item.worstAbsoluteError)
                ].joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - CSV (deterministic; latency is opt-in)

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.6g", value)
    }

    private static func field(_ text: String) -> String {
        text.replacingOccurrences(of: ",", with: ";")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    static let traceHeader = [
        "epoch_start_unix", "epoch_end_unix_exclusive", "timezone", "session_id", "algorithm_version",
        "variant", "hr_bpm", "hr_sd_5min", "hr_sd_11min", "flat_percentile", "move_fraction",
        "dynamic_motion_fraction", "jerk_max", "resp_regularity", "rmssd_ms", "sdnn_ms", "rr_pairs",
        "nn_beats", "rr_artifact_fraction", "nn_coverage", "nn_coverage_raw", "nn_over_delivery", "local_hr_z", "robust_hr_z", "z_hr_var",
        "z_move", "clock", "cycle_deep_prior", "cycle_rem_prior", "deep_gate_penalty",
        "deep_latency_penalty", "rem_latency_penalty", "v2_deep_hr_term", "v2_deep_rmssd_term",
        "deep_score", "rem_score", "light_score", "wake_score", "local_margin",
        "local_winner_before_guard", "local_winner_after_guard", "sequence_winner", "final_stage",
        "override_reason", "band_state3_epoch", "missing_features", "v1_final_stage", "v2_enabled",
        "rr_eligible_adjacent_pairs", "rr_adjacent_pair_retention"
    ].joined(separator: ",")

    /// Epoch decision trace. Scores are log-emissions, not probabilities. RR
    /// statistics (rmssd, sdnn, nn_*) span the epoch +-90 s, not 30 s. Health
    /// data: keep local; the owner decides whether to share an export.
    static func traceCSV(trace: [SleepStager.StageDecisionEvidence], variant: String,
                         algorithmVersion: String, timezoneIdentifier: String, sessionID: String,
                         v1Final: [Int: SleepStage]? = nil) -> String {
        var lines = [traceHeader]
        lines.reserveCapacity(trace.count + 1)
        for row in trace {
            let columns: [String] = [
                String(row.startUnix), String(row.endUnixExclusive), field(timezoneIdentifier),
                field(sessionID), field(algorithmVersion), field(variant),
                number(row.hr), number(row.hrVar), number(row.hrFlat11), number(row.flatPercentile),
                number(row.moveFrac), number(row.dynamicMotionFraction), number(row.jerkMax),
                number(row.respReg), number(row.rmssd), number(row.sdnn), String(row.rrPairs),
                String(row.nnBeats), number(row.rrArtifactFraction), number(row.nnCoverage),
                number(row.nnCoverageRaw), row.nnOverDelivery.map { $0 ? "1" : "0" } ?? "",
                number(row.localHRZ), number(row.robustHRZ),
                number(row.zVar), number(row.zMove), number(row.clock), number(row.cycleDeepPrior),
                number(row.cycleRemPrior), number(row.deepGatePenalty), number(row.deepLatencyPenalty),
                number(row.remLatencyPenalty), number(row.v2DeepHRTerm), number(row.v2DeepRMSSDTerm),
                number(row.deepEmission), number(row.remEmission), number(row.lightEmission),
                number(row.wakeEmission), number(row.localMargin),
                row.localWinnerBeforeGuard.rawValue, row.localWinnerAfterGuard.rawValue,
                row.sequenceWinner.rawValue, row.finalStage.rawValue, row.overrideReason ?? "",
                row.bandState3Epoch ? "1" : "0", row.missingFeatures.joined(separator: "|"),
                v1Final?[row.startUnix]?.rawValue ?? "", row.v2Enabled ? "1" : "0",
                String(row.rrEligibleAdjacentPairs), number(row.rrAdjacentPairRetention)
            ]
            lines.append(columns.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static let summaryHeader = [
        "night", "variant", "deep_min", "light_min", "rem_min", "wake_min", "unclassified_min",
        "window_min", "transitions", "valid_epochs", "conservation_ok", "epoch_agreement_vs_v1",
        "err_deep", "err_light", "err_rem", "err_wake", "err_restorative", "err_total_sleep",
        "latency_ms"
    ].joined(separator: ",")

    static func summaryCSV(night: String, comparison: Comparison, reference: Reference? = nil,
                           includeLatency: Bool = false) -> String {
        var lines = [summaryHeader]
        for result in [comparison.v1] + comparison.variants {
            let errors = reference.map { signedErrors(result.summary, reference: $0) } ?? [:]
            let s = result.summary
            let columns: [String] = [
                field(night), result.name, number(s.deepMinutes), number(s.lightMinutes),
                number(s.remMinutes), number(s.wakeMinutes), number(s.unclassifiedMinutes),
                number(s.windowMinutes), String(s.transitions), String(s.validEpochs),
                result.conservationHolds ? "1" : "0", number(result.epochAgreementWithV1),
                number(errors["deep"]), number(errors["light"]), number(errors["rem"]),
                number(errors["wake"]), number(errors["restorative"]), number(errors["total_sleep"]),
                includeLatency ? number(result.latencyMilliseconds) : ""
            ]
            lines.append(columns.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

import Foundation

/// Bounded multi-night nocturnal-HR reference for the V2 shadow engine.
///
/// A personal baseline is built ONLY from other nights' own staging traces and
/// is blended with the current night at no more than 50 % (see
/// `robustHRReference`), so the night's own data always dominates. It is an
/// input to the opt-in shadow engine only; production V1 never reads it.
///
/// Production-faithful validation must use `priorNightBaselines` (only earlier
/// nights, no future leakage). `leaveOneOutBaselines` uses later nights too and
/// is for retrospective analysis only.
extension SleepStager {
    /// Median and MAD of the valid epoch-mean HR of one night. The population is
    /// the same set of epochs `robustHRReference` uses for the current night, so
    /// a night's summary and its in-night reference are on one scale.
    struct NightHRSummary: Equatable {
        let medianHR: Double
        let madHR: Double
        let validEpochs: Int
    }

    /// Fewer usable nights than this and no personal baseline is formed.
    static let minPersonalBaselineNights = 5
    /// One hour of valid 30-second epochs. Shorter nights are not representative.
    static let minNightEpochsForBaseline = 120

    static func nightHRSummary(trace: [StageDecisionEvidence]) -> NightHRSummary? {
        let hrs = trace.compactMap(\.hr).filter { $0.isFinite }
        guard hrs.count >= minNightEpochsForBaseline else { return nil }
        let median = Stats.median(hrs)
        let mad = Stats.median(hrs.map { abs($0 - median) })
        guard median.isFinite, mad.isFinite else { return nil }
        return NightHRSummary(medianHR: median, madHR: mad, validEpochs: hrs.count)
    }

    /// Median of nightly medians and median of nightly MADs. Both are robust to a
    /// single unusual night (illness, alcohol, travel).
    static func personalBaseline(from nights: [NightHRSummary]) -> V2Options.PersonalHRBaseline? {
        let usable = nights.filter {
            $0.validEpochs >= minNightEpochsForBaseline
                && $0.medianHR.isFinite && $0.madHR.isFinite && $0.madHR >= 0
        }
        guard usable.count >= minPersonalBaselineNights else { return nil }
        return V2Options.PersonalHRBaseline(
            medianHR: Stats.median(usable.map(\.medianHR)),
            madHR: Stats.median(usable.map(\.madHR)),
            nights: usable.count)
    }

    /// Baseline for each night from the `window` nights BEFORE it (chronological
    /// order, nil = night without usable data). Never reads the night itself or a
    /// later night.
    static func priorNightBaselines(_ nights: [NightHRSummary?], window: Int = 28)
        -> [V2Options.PersonalHRBaseline?] {
        nights.indices.map { index in
            let lower = max(0, index - max(1, window))
            var prior: [NightHRSummary] = []
            for earlier in lower..<index {
                if let night = nights[earlier] { prior.append(night) }
            }
            return personalBaseline(from: prior)
        }
    }

    /// Baseline for each night from every OTHER night. Retrospective analysis only.
    static func leaveOneOutBaselines(_ nights: [NightHRSummary?]) -> [V2Options.PersonalHRBaseline?] {
        nights.indices.map { index in
            var others: [NightHRSummary] = []
            for (other, night) in nights.enumerated() where other != index {
                if let night { others.append(night) }
            }
            return personalBaseline(from: others)
        }
    }
}

extension SleepStagerReplay {
    /// Variants that add a personal baseline to the HR-level term and to the
    /// combined candidate, for an A/B against the same variants without one.
    static func personalizedVariants(baseline: SleepStager.V2Options.PersonalHRBaseline) -> [Variant] {
        var hrOnly = SleepStager.V2Options()
        hrOnly.robustHRDeepWeight = 0.4
        hrOnly.personalBaseline = baseline
        var candidate = SleepStager.V2Options.candidate
        candidate.personalBaseline = baseline
        return [
            Variant(name: "robust_hr_deep_0_4_personal", shadowV16: false, v2: hrOnly),
            Variant(name: "candidate_v2_personal", shadowV16: false, v2: candidate)
        ]
    }
}

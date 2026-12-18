import Foundation

/// Baseline-relative recovery and stress scores plus the band's SpO2 candidate
/// summary, ported from `whoop/health.py`. None of these are WHOOP scores, and
/// a missing baseline produces no number instead of a fabricated one.
enum Recovery {
    static let minBaselineDays = 7
    static let hrvWeight = 0.5
    static let rhrWeight = 0.2
    static let sleepWeight = 0.3

    static let stressMax = 3.0
    static let stressElevatedSD = 1.0
    static let stressHighSD = 2.0

    /// Baseline-relative 0-100 recovery estimate.
    ///
    /// Higher HRV than your own norm and lower resting HR than your own norm
    /// both push the score up; sleep is scored against your stated need.
    /// Components are renormalised over whatever is available, and fewer than
    /// seven baseline days yields no score at all.
    static func score(
        lnRMSSD: Double?,
        rhr: Double?,
        sleepHours: Double?,
        sleepNeedHours: Double?,
        baseline: Baseline?,
        respiratoryRate: Double? = nil,
        respiratoryRateBaseline: Double? = nil,
        sleepPerformance: Double? = nil,
        nocturnalStress: Double? = nil
    ) -> RecoveryResult {
        guard let baseline, baseline.days >= minBaselineDays else {
            return RecoveryResult(
                score: nil,
                reason: "needs at least \(minBaselineDays) days of baseline",
                hrvComponent: nil, rhrComponent: nil, sleepComponent: nil
            )
        }
        guard let lnRMSSD, lnRMSSD.isFinite, let rhr, rhr.isFinite, rhr > 0,
              baseline.lnRMSSDMean.isFinite, baseline.lnRMSSDSD.isFinite,
              baseline.rhrMean.isFinite, baseline.rhrSD.isFinite,
              baseline.lnRMSSDSD >= 0, baseline.rhrSD >= 0 else {
            return RecoveryResult(
                score: nil,
                reason: "needs HRV and resting HR from a rest/sleep window",
                hrvComponent: nil, rhrComponent: nil, sleepComponent: nil
            )
        }

        let hrvZ = baseline.lnRMSSDSD > 0
            ? (lnRMSSD - baseline.lnRMSSDMean) / baseline.lnRMSSDSD
            : 0.0
        let rhrZ = baseline.rhrSD > 0
            ? -(rhr - baseline.rhrMean) / baseline.rhrSD
            : 0.0
        let hrvComponent = logistic(hrvZ)
        let rhrComponent = logistic(rhrZ)

        var weighted = hrvComponent * hrvWeight + rhrComponent * rhrWeight
        var weight = hrvWeight + rhrWeight
        var sleepComponent: Double?
        if let sleepPerformance, sleepPerformance.isFinite, sleepPerformance >= 0 {
            let sleep = min(100.0, sleepPerformance)
            sleepComponent = sleep
            weighted += sleep * sleepWeight
            weight += sleepWeight
        } else if let sleepHours, sleepHours.isFinite, sleepHours >= 0,
                  let sleepNeedHours, sleepNeedHours.isFinite, sleepNeedHours > 0 {
            let sleep = 100.0 * min(sleepHours / sleepNeedHours, 1.0)
            sleepComponent = sleep
            weighted += sleep * sleepWeight
            weight += sleepWeight
        }
        var score = weighted / weight
        if let respiratoryRate, let respiratoryRateBaseline,
           respiratoryRate.isFinite, respiratoryRateBaseline.isFinite, respiratoryRateBaseline > 0 {
            let delta = respiratoryRate - respiratoryRateBaseline
            if delta >= 1.2 {
                // WHOOP illness indicator: elevation of >= 1.2 rpm above baseline dampens recovery
                let excess = delta - 1.0
                let damping = max(0.0, min(0.25, 0.10 * excess))
                score *= (1.0 - damping)
            }
        }
        if let nocturnalStress, nocturnalStress.isFinite, nocturnalStress > 1.5 {
            // Elevated nocturnal stress (sympathetic overdrive) dampens recovery
            let excess = nocturnalStress - 1.5
            let stressDamping = max(0.0, min(0.15, 0.08 * excess))
            score *= (1.0 - stressDamping)
        }
        return RecoveryResult(
            score: Stats.rounded(score, 1),
            reason: nil,
            hrvComponent: Stats.rounded(hrvComponent, 1),
            rhrComponent: Stats.rounded(rhrComponent, 1),
            sleepComponent: sleepComponent.map { Stats.rounded($0, 1) }
        )
    }

    /// Standard deviations of lnRMSSD below the personal awake-quiet norm,
    /// clipped to 0-3. At or above the norm the index is 0 — HRV above normal
    /// is not "negative stress". The baseline MUST come from awake-quiet
    /// windows: exercise also collapses RMSSD, for metabolic rather than
    /// psychological reasons, so only verified-quiet HRV belongs here.
    static func stressIndex(lnRMSSD: Double?, baseline: Baseline?, lastUpdateUnix: Int? = nil) -> StressResult {
        guard let baseline, baseline.days >= minBaselineDays else {
            let diag = StressDiagnostics(
                baselineMean: baseline?.lnRMSSDMean,
                baselineSD: baseline?.lnRMSSDSD,
                baselineDays: baseline?.days ?? 0,
                eligibleRRWindows: 0,
                rejectedRRWindows: nil,
                unclampedScore: nil,
                finalScore: nil,
                lastUpdateUnix: lastUpdateUnix,
                unavailableReason: "needs at least \(minBaselineDays) days of awake-quiet baseline"
            )
            return StressResult(
                index: nil,
                reason: "needs at least \(minBaselineDays) days of awake-quiet baseline",
                diagnostics: diag
            )
        }
        guard let lnRMSSD, lnRMSSD.isFinite else {
            let diag = StressDiagnostics(
                baselineMean: baseline.lnRMSSDMean,
                baselineSD: baseline.lnRMSSDSD,
                baselineDays: baseline.days,
                eligibleRRWindows: 0,
                rejectedRRWindows: nil,
                unclampedScore: nil,
                finalScore: nil,
                lastUpdateUnix: lastUpdateUnix,
                unavailableReason: "needs HRV from a verified-quiet window"
            )
            return StressResult(index: nil, reason: "needs HRV from a verified-quiet window", diagnostics: diag)
        }
        guard baseline.lnRMSSDSD.isFinite, baseline.lnRMSSDSD > 0,
              baseline.lnRMSSDMean.isFinite else {
            let diag = StressDiagnostics(
                baselineMean: baseline.lnRMSSDMean,
                baselineSD: baseline.lnRMSSDSD,
                baselineDays: baseline.days,
                eligibleRRWindows: 0,
                rejectedRRWindows: nil,
                unclampedScore: nil,
                finalScore: nil,
                lastUpdateUnix: lastUpdateUnix,
                unavailableReason: "baseline has no HRV variation to scale against"
            )
            return StressResult(index: nil, reason: "baseline has no HRV variation to scale against", diagnostics: diag)
        }
        let deviation = (baseline.lnRMSSDMean - lnRMSSD) / baseline.lnRMSSDSD
        let unclamped = max(0.0, min(stressMax, deviation))
        let final = Stats.rounded(unclamped, 2)
        let diag = StressDiagnostics(
            baselineMean: baseline.lnRMSSDMean,
            baselineSD: baseline.lnRMSSDSD,
            baselineDays: baseline.days,
            eligibleRRWindows: 1,
            rejectedRRWindows: nil,
            unclampedScore: deviation.isFinite ? deviation : nil,
            finalScore: final,
            lastUpdateUnix: lastUpdateUnix,
            unavailableReason: nil
        )
        return StressResult(
            index: final,
            reason: nil,
            diagnostics: diag
        )
    }

    /// Mean of the band's in-band SpO2 candidates, or no value at all.
    ///
    /// NOT a validated SpO2. The band banks one candidate byte per second only
    /// while it records sleep; 70-100 is the candidate range, bit-7 values are
    /// saturation sentinels, other nonzero values are diagnostic codes. It
    /// never feeds a score.
    static func spo2Summary(_ samples: [V18Sample]) -> Spo2Summary {
        // BLE history transfers can replay the same second after reconnect.
        // Each recorded second contributes at most one candidate to the mean.
        // Prefer an eligible on-wrist reading over a duplicate off-wrist or
        // diagnostic record; equal-quality replays retain the first record.
        func isEligible(_ sample: V18Sample) -> Bool {
            guard sample.wearing, let pct = sample.spo2CandidatePct else { return false }
            return (V18Decoder.spo2CandidateMin...V18Decoder.spo2CandidateMax).contains(pct)
        }
        var bySecond: [Int: V18Sample] = [:]
        for sample in samples {
            let eligible = isEligible(sample)
            if let previous = bySecond[sample.unix] {
                let previousEligible = isEligible(previous)
                if !eligible || previousEligible { continue }
            }
            bySecond[sample.unix] = sample
        }
        let unique = bySecond.values
        let inBand = unique.compactMap { sample -> Double? in
            guard sample.wearing, let pct = sample.spo2CandidatePct,
                  pct >= V18Decoder.spo2CandidateMin && pct <= V18Decoder.spo2CandidateMax
            else { return nil }
            return Double(pct)
        }
        let saturated = unique.filter { $0.spo2CandidateKind == .saturated }.count
        let diagnostic = unique.filter { $0.spo2CandidateKind == .diagnostic }.count
        guard !inBand.isEmpty else {
            return Spo2Summary(
                pct: nil,
                readings: 0,
                saturated: saturated,
                diagnostic: diagnostic,
                reason: "the strap produced no eligible in-band (70-100) candidate — no SpO2 % is produced"
            )
        }
        return Spo2Summary(
            pct: Stats.rounded(Stats.mean(inBand), 1),
            readings: inBand.count,
            saturated: saturated,
            diagnostic: diagnostic,
            reason: nil
        )
    }

    static func logistic(_ z: Double) -> Double {
        100.0 / (1.0 + exp(-z))
    }
}

/// Stress diagnostic metadata for explaining zero or unavailable stress values.
struct StressDiagnostics: Codable, Equatable {
    let baselineMean: Double?
    let baselineSD: Double?
    let baselineDays: Int
    let eligibleRRWindows: Int
    // nil until the actual rejected-window count is available from the producer.
    let rejectedRRWindows: Int?
    let unclampedScore: Double?
    let finalScore: Double?
    let lastUpdateUnix: Int?
    let unavailableReason: String?
}


/// Capture-local, uncalibrated candidate aggregation. Equal weight per
/// qualifying burst, rather than per candidate second. Not an SpO2 reading.
struct OxygenWindowEvidence: Equatable {
    let candidateMean: Double?
    let observedWindows: Int
    let acceptedWindows: Int
    let acceptedSeconds: Int

    var nightlySummary: DayMetrics.OxygenBurstSummary {
        .init(medianOfWindowMedians: candidateMean, observedWindows: observedWindows,
              qualifyingWindows: acceptedWindows, validSeconds: acceptedSeconds)
    }

    static func calculate(_ samples: [V18Sample]) -> Self {
        // An absent/status replay must not displace a valid sample, but two
        // disagreeing eligible readings at the same second are ambiguous.
        func eligible(_ row: V18Sample) -> Int? {
            guard row.header.version == 18, row.wearing, row.spo2CandidateKind == .pct,
                  let pct = row.spo2CandidatePct, (70...100).contains(pct),
                  row.spo2CandidateRaw == pct else { return nil }
            return pct
        }
        var observedValues: [Int: Int] = [:]
        var conflicts = Set<Int>()
        for row in samples {
            guard let value = eligible(row) else { continue }
            if let previous = observedValues[row.unix], previous != value {
                conflicts.insert(row.unix)
            } else { observedValues[row.unix] = value }
        }
        let rows = HistoricalCaptureRecovery.merged(samples).values.sorted { $0.unix < $1.unix }
        var current: [Double] = []
        var last: Int?
        var medians: [Double] = []
        var observed = 0
        var seconds = 0
        func finish() {
            guard last != nil else { return }
            observed += 1
            if current.count >= 5 {
                medians.append(Stats.median(current))
                seconds += current.count
            }
            current.removeAll()
            last = nil
        }
        for row in rows {
            guard row.wearing else { finish(); continue }
            guard let raw = row.spo2CandidateRaw, raw != 0 else { continue }
            if let previous = last, row.unix - previous > 2 { finish() }
            last = row.unix
            if !conflicts.contains(row.unix), let pct = eligible(row) {
                current.append(Double(pct))
            }
        }
        finish()
        // Each qualifying burst receives equal weight (LeonardSEO sections
        // 13 and 18). Exact-night callers persist this separately from the
        // older per-second mean. No calibration, range or scoring claim.
        return Self(candidateMean: medians.isEmpty ? nil : Stats.rounded(Stats.median(medians), 1),
                    observedWindows: observed, acceptedWindows: medians.count, acceptedSeconds: seconds)
    }
}


/// Phase 5 signal-quality gate, uncalibrated V18 byte-74 candidate only.
/// Missing motion/PSNR and conflicting replays are NOT quality evidence.
/// No fallback to an unfiltered mean and no clinical SpO2 promotion.
struct OxygenHighSignalEvidence: Equatable, Encodable {
    // V2 publishes the median of quality-gated burst medians. The V1
    // per-second mean remains available for diagnostics, never as a fallback.
    static let recipeV2 = "v18-byte74-low-motion-psnr-a-burst-median-v2"
    static let recipeV3 = "v18-byte74-low-motion-psnr-a-burst-median-status-v3"
    // Candidate V3 is evaluated on this draft; retained V2 provenance remains valid.
    static let recipe = recipeV3
    /// All historically qualified recipes accepted for display/migration.
    /// Original provenance on persisted rows is always preserved intact.
    static let qualifiedRecipes: Set<String> = [recipeV2, recipeV3]
    let candidateMean: Double?
    let candidateMedian: Double?
    let acceptedSeconds: Int
    let eligibleSeconds: Int
    let observedWindows: Int
    let acceptedWindows: Int
    let acceptedWindowSeconds: Int

    static func calculate(_ samples: [V18Sample]) -> Self {
        var observations: [Int: V18Sample] = [:]
        var conflicts = Set<Int>()
        for row in samples {
            if let old = observations[row.unix] {
                if old.spo2CandidateRaw != row.spo2CandidateRaw ||
                    old.spo2CandidatePct != row.spo2CandidatePct ||
                    old.spo2CandidateKind != row.spo2CandidateKind ||
                    old.psnrA != row.psnrA || old.dynamicAccelG != row.dynamicAccelG ||
                    old.opticalSaturated != row.opticalSaturated ||
                    old.wearing != row.wearing {
                    conflicts.insert(row.unix)
                }
            } else { observations[row.unix] = row }
        }
        var accepted: [Double] = []
        var eligible = 0
        var current: [Double] = []
        var last: Int?
        var medians: [Double] = []
        var observed = 0
        var windowSeconds = 0
        func finishWindow() {
            guard last != nil else { return }
            observed += 1
            if current.count >= 5 {
                medians.append(Stats.median(current))
                windowSeconds += current.count
            }
            current.removeAll()
            last = nil
        }
        // Nonzero wire bytes (including rejected diagnostic/saturation values)
        // establish burst boundaries, not the distribution of accepted values.
        // Never merge separate scheduled measurements just to reach five seconds.
        for unix in observations.keys.sorted() {
            guard !conflicts.contains(unix), let row = observations[unix] else { continue }
            guard row.wearing else { finishWindow(); continue }
            guard let raw = row.spo2CandidateRaw, raw != 0 else { continue }
            if let previous = last, unix - previous > 2 { finishWindow() }
            last = unix
            guard row.spo2CandidateKind == .pct,
                  let value = row.spo2CandidatePct, (70...100).contains(value),
                  raw == value else { continue }
            eligible += 1
            // A positive reference-derived saturation flag disqualifies this
            // research candidate. Missing legacy status is not labelled clean
            // and retains the pre-existing PSNR/motion qualification policy.
            guard row.opticalSaturated != true,
                  let psnr = row.psnrA, psnr >= 35,
                  let motion = row.dynamicAccelG, motion.isFinite, (0...0.02).contains(motion)
            else { continue }
            accepted.append(Double(value))
            current.append(Double(value))
        }
        finishWindow()
        return Self(candidateMean: accepted.count >= 5 ? Stats.rounded(Stats.mean(accepted), 1) : nil,
                    candidateMedian: medians.isEmpty ? nil : Stats.rounded(Stats.median(medians), 1),
                    acceptedSeconds: accepted.count, eligibleSeconds: eligible,
                    observedWindows: observed, acceptedWindows: medians.count,
                    acceptedWindowSeconds: windowSeconds)
    }
}

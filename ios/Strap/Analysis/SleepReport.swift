import Foundation

/// Sleep performance and consistency, ported from `whoop/sleep_analysis.py`.
/// A transparent local composite — NOT WHOOP's Sleep Performance and not the
/// Phillips 2017 Sleep Regularity Index, which needs full-day epoch data.
enum SleepReport {
    static let consistencyToleranceMin = 60
    static let minConsistencyNights = 2
    static let stressWindowS = 300

    // MARK: - Consistency

    static func minutesOfDay(_ unix: Int, calendar: Calendar = .current) -> Int {
        // Sleep consistency compares local bed/wake clock times, not UTC.
        let parts = calendar.dateComponents(
            [.hour, .minute],
            from: Date(timeIntervalSince1970: TimeInterval(unix))
        )
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    static func circularDeviation(_ a: Int, _ b: Int) -> Int {
        let distance = abs(a - b) % 1440
        return min(distance, 1440 - distance)
    }

    /// Same rule as the Python reference: choose the candidate value with the
    /// lowest total circular distance, first minimum on a tie.
    static func circularMedian(_ values: [Int]) -> Int {
        var best = values[0]
        var bestCost = Int.max
        for candidate in values {
            let cost = values.reduce(0) { $0 + circularDeviation(candidate, $1) }
            if cost < bestCost {
                bestCost = cost
                best = candidate
            }
        }
        return best
    }

    /// Percent of nights whose bedtime AND wake time sit within +/-60 min of
    /// the personal medians, plus how many nights were usable.
    static func consistency(nights: [NightSpan], calendar: Calendar = .current) -> (pct: Double?, nights: Int) {
        let usable = nights.filter { $0.endUnix > $0.startUnix }
        guard usable.count >= minConsistencyNights else { return (nil, usable.count) }
        let beds = usable.map { minutesOfDay($0.startUnix, calendar: calendar) }
        let wakes = usable.map { minutesOfDay($0.endUnix, calendar: calendar) }
        let bedMedian = circularMedian(beds)
        let wakeMedian = circularMedian(wakes)
        var consistent = 0
        for (bed, wake) in zip(beds, wakes)
        where circularDeviation(bed, bedMedian) <= consistencyToleranceMin
            && circularDeviation(wake, wakeMedian) <= consistencyToleranceMin {
            consistent += 1
        }
        let pct = 100.0 * Double(consistent) / Double(usable.count)
        return (Stats.rounded(pct, 1), usable.count)
    }

    // MARK: - Sleep stress

    private struct StressBucket: Hashable {
        let period: Int
        let window: Int
    }

    /// Share of 5-minute sleep windows in each stress band, scored against the
    /// sleep baseline. High >= 2 SD below the norm, medium >= 1 SD, matching
    /// the daytime stress rule. Unavailable until 7 sleep nights exist.
    static func stressSplit(
        samples: [V18Sample],
        periods: [SleepPeriod],
        baseline: Baseline?
    ) -> StressSplit {
        guard let baseline, baseline.days >= Recovery.minBaselineDays else {
            return StressSplit(
                highPct: nil, mediumPct: nil, lowPct: nil, windows: 0,
                reason: "needs at least \(Recovery.minBaselineDays) sleep nights of baseline"
            )
        }
        // Preserve the record clock and invalid-beat boundaries. Flattening
        // only valid RR values joins unrelated beats across missing seconds.
        // Keep the existing 300...2000 ms stress range and 5-minute buckets;
        // the shared historical HRV estimator also enforces its clean-beat floor.
        var buckets: [StressBucket: [V18Sample]] = [:]
        for sample in samples where sample.wearing {
            for (periodIndex, period) in periods.enumerated()
            where period.startUnix <= sample.unix && sample.unix <= period.endUnix {
                let key = StressBucket(
                    period: periodIndex,
                    window: (sample.unix - period.startUnix) / stressWindowS
                )
                buckets[key, default: []].append(sample)
                break
            }
        }

        var high = 0
        var medium = 0
        var low = 0
        var scored = 0
        for rows in buckets.values {
            let result = Recovery.stressIndex(
                lnRMSSD: Hrv.fromSamples(rows, rrRange: 300...2000).lnRMSSD, baseline: baseline
            )
            guard let index = result.index else { continue }
            scored += 1
            if index >= Recovery.stressHighSD {
                high += 1
            } else if index >= Recovery.stressElevatedSD {
                medium += 1
            } else {
                low += 1
            }
        }
        guard scored > 0 else {
            return StressSplit(
                highPct: nil, mediumPct: nil, lowPct: nil, windows: 0,
                reason: "no R-R beats in the sleep windows"
            )
        }
        let total = Double(scored)
        return StressSplit(
            highPct: Stats.rounded(100.0 * Double(high) / total, 1),
            mediumPct: Stats.rounded(100.0 * Double(medium) / total, 1),
            lowPct: Stats.rounded(100.0 * Double(low) / total, 1),
            windows: scored,
            reason: nil
        )
    }

    // MARK: - Experimental score (shadow only)
    /// User-approved exploratory regression fitted on WHOOP-derived inputs.
    /// Not a proprietary WHOOP formula. Never feeds Home, Recovery, or history.
    /// Percent inputs must be on a 0...100 scale; missing stress is not zero.
    static func experimentalPerformance(
        sufficiency: Double, consistency: Double?, efficiency: Double, highStress: Double?
    ) -> Double? {
        guard let consistency, let highStress else { return nil }
        let inputs = [sufficiency, consistency, efficiency, highStress]
        guard inputs.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else { return nil }
        let score = -9.4046 + 0.7941 * sufficiency + 0.3061 * consistency
            + 0.1019 * efficiency - 0.4326 * highStress
        return min(100, max(0, score))
    }

    /// Independent stress proxy for the shadow score only. Keep the existing
    /// production split unchanged. Count observed seconds, not nominal buckets,
    /// and use gap-aware RR analysis. Unknown time is not low stress.
    static func experimentalHighSleepStress(
        samples: [V18Sample], period: SleepPeriod, baseline: Baseline?
    ) -> Double? {
        guard let baseline, baseline.days >= Recovery.minBaselineDays,
              period.endUnix >= period.startUnix else { return nil }
        var buckets: [Int: [V18Sample]] = [:]
        // Canonical choice is per integer second; keep every candidate in
        // the exact report window, then merge. Outside seconds cannot affect
        // the winner or any of the window calculations below.
        let nightSamples = samples.filter { $0.unix >= period.startUnix && $0.unix <= period.endUnix }
        for row in HistoricalCaptureRecovery.merged(nightSamples).values {
            guard row.wearing, row.unix >= period.startUnix, row.unix <= period.endUnix,
                  row.rrIntervalsMS.contains(where: { (300...2000).contains($0) }) else { continue }
            buckets[(row.unix - period.startUnix) / stressWindowS, default: []].append(row)
        }
        var scoredSeconds = 0
        var highSeconds = 0
        for rows in buckets.values {
            let ordered = rows.sorted { $0.unix < $1.unix }
            guard let first = ordered.first, let last = ordered.last else { continue }
            let rrSeconds = ordered.flatMap(\.rrIntervalsMS).filter { (300...2000).contains($0) }
                .reduce(0.0) { $0 + Double($1) / 1000 }
            guard ordered.count >= StressWindows.minimumCoveredSeconds,
                  rrSeconds >= StressWindows.minimumRRDurationSeconds,
                  rrSeconds <= Double(last.unix - first.unix + 1) * 1.05 else { continue }
            guard let index = Recovery.stressIndex(
                lnRMSSD: Hrv.fromSamples(ordered, rrRange: 300...2000).lnRMSSD,
                baseline: baseline).index else { continue }
            scoredSeconds += ordered.count
            if index >= Recovery.stressHighSD { highSeconds += ordered.count }
        }
        let expected = period.endUnix - period.startUnix + 1
        guard expected > 0, scoredSeconds > 0,
              Double(scoredSeconds) / Double(expected) >= 0.8 else { return nil }
        return 100 * Double(highSeconds) / Double(scoredSeconds)
    }

    // MARK: - Canonical session report

    /// Production reports use the exact same staged session as Home and Recovery.
    /// Near-complete estimates are opt-in and only used by the sleep screens.
    static func analyze(
        samples: [V18Sample], session: SleepSession, needHours: Double,
        nights: [NightSpan], sleepBaseline: Baseline?,
        sleepNeedBreakdown: SleepNeedBreakdown? = nil,
        nocturnalStressV2: StressEngineV2.StressSplitV2? = nil,
        useSPC2: Bool = true, allowNearCompleteEstimate: Bool = false,
        calendar: Calendar = .current
    ) -> SleepAnalysis? {
        let estimate = allowNearCompleteEstimate ? session.nearCompleteAsleepHours : nil
        // Evaluate efficiency over classified time. Unknown epochs belong to neither stage.
        let estimatedEfficiency = estimate.map { 100 * $0 / ($0 + session.classifiedAwakeHours) }
        guard let asleep = session.asleepHours ?? estimate,
              let efficiency = session.efficiencyPct ?? estimatedEfficiency,
              needHours.isFinite, needHours > 0 else { return nil }
        let consistencyCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let consistencyResult = consistency(nights: nights, calendar: consistencyCalendar)
        let period = SleepPeriod(
            startUnix: session.startUnix, endUnix: session.endUnix - 1,
            quietFraction: efficiency / 100, meanHR: 0, wakeEvents: session.movementBouts
        )
        let stress = stressSplit(samples: samples, periods: [period], baseline: sleepBaseline)
        let hoursPct = min(100, 100 * asleep / needHours)
        var components = [hoursPct, efficiency]
        if let pct = consistencyResult.pct { components.append(pct) }
        if let high = stress.highPct { components.append(100 - high) }
        let experimental = estimate == nil && consistencyResult.nights >= 4 ? experimentalPerformance(
            sufficiency: hoursPct, consistency: consistencyResult.pct, efficiency: efficiency,
            highStress: experimentalHighSleepStress(samples: samples, period: period, baseline: sleepBaseline)
        ) : nil
        let legacy = Stats.mean(components)
        let decision = SleepPerformanceSPC2.select(
            asleepHours: asleep, needHours: needHours,
            consistencyPct: consistencyResult.pct, legacyScore: legacy,
            enabled: useSPC2)
        return SleepAnalysis(
            hours: asleep, needHours: needHours,
            hoursVsNeededPct: hoursPct, efficiencyPct: efficiency,
            wakeEvents: session.movementBouts,
            consistencyPct: consistencyResult.pct, consistencyNights: consistencyResult.nights,
            stress: stress, performancePct: decision.score, nocturnalStressV2: nocturnalStressV2,
            sleepNeedBreakdown: sleepNeedBreakdown, experimentalPerformancePct: experimental,
            performanceModel: decision.model, legacyPerformancePct: legacy
        )
    }

    // MARK: - Legacy reference composite (not used by the app pipeline)

    /// Equal-weight mean of whichever components are available. WHOOP's
    /// weighting is proprietary; this is our own composite.
    static func analyze(
        samples: [V18Sample],
        periods: [SleepPeriod],
        needHours: Double,
        nights: [NightSpan],
        sleepBaseline: Baseline?,
        nocturnalStressV2: StressEngineV2.StressSplitV2? = nil
    ) -> SleepAnalysis? {
        guard !periods.isEmpty, needHours.isFinite, needHours > 0,
              periods.allSatisfy({ $0.durationS > 0 }) else { return nil }
        let hours = SleepDetect.totalHours(periods)
        let totalSeconds = periods.reduce(0) { $0 + $1.durationS }
        let efficiency = 100.0
            * periods.reduce(0.0) { $0 + $1.quietFraction * Double($1.durationS) }
            / Double(totalSeconds)
        let consistencyResult = consistency(nights: nights)
        let stress = stressSplit(samples: samples, periods: periods, baseline: sleepBaseline)
        // Detected periods include short awake gaps. Score actual estimated
        // asleep duration, not the entire time in bed.
        let estimatedAsleepHours = hours * min(100.0, max(0.0, efficiency)) / 100.0
        let hoursComponent = min(100.0, 100.0 * estimatedAsleepHours / needHours)

        var components: [Double] = [hoursComponent, efficiency]
        if let pct = consistencyResult.pct { components.append(pct) }
        if let high = stress.highPct { components.append(100.0 - high) }

        return SleepAnalysis(
            hours: hours,
            needHours: needHours,
            hoursVsNeededPct: Stats.rounded(hoursComponent, 1),
            efficiencyPct: Stats.rounded(efficiency, 1),
            wakeEvents: periods.reduce(0) { $0 + $1.wakeEvents },
            consistencyPct: consistencyResult.pct,
            consistencyNights: consistencyResult.nights,
            stress: stress,
            performancePct: Stats.rounded(Stats.mean(components), 1),
            nocturnalStressV2: nocturnalStressV2
        )
    }
}

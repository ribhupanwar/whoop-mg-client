import Foundation

/// Awake stress share: the same 5-minute lnRMSSD windows as the sleep split,
/// but scored against the awake-quiet baseline. Used by the Stress detail
/// screen for the whole day and again with workouts removed. Local estimate,
/// not any proprietary algorithm.
enum StressWindows {
    static let windowSeconds = 300
    static let maxRestingAccelG = Hrv.restingQuietAccelG
    // Match the existing five-minute HRV coverage floor, not a WHOOP calibration.
    static let minimumCoveredSeconds = 150
    static let minimumRRDurationSeconds = 75.0

    static func outsideWorkouts(
        samples: [V18Sample], baseline: Baseline?, sleep: [(start: Int, end: Int)],
        activities: [ActivitySession], isDeleted: (ActivitySession) -> Bool
    ) -> StressSplit {
        let workouts = activities.filter { !isDeleted($0) }.map { (start: $0.startUnix, end: $0.endUnix) }
        return share(samples: samples, baseline: baseline, excluded: sleep + workouts)
    }

    private static func bucketedRR(
        samples: [V18Sample],
        excluded: [(start: Int, end: Int)]
    ) -> (buckets: [Int: [V18Sample]], coveredSeconds: [Int: Int]) {
        // Select the canonical record before the quiet/contact gates.
        // Otherwise a quiet stale duplicate can survive after the canonical
        // moving or missing-RR observation was rejected.
        var uniqueBySecond: [Int: V18Sample] = [:]
        for sample in HistoricalCaptureRecovery.merged(samples).values {
            guard sample.wearing, !sample.rrIntervalsMS.isEmpty else { continue }
            guard let accel = sample.dynamicAccelG, accel.isFinite,
                  (0...maxRestingAccelG).contains(accel) else { continue }
            if excluded.contains(where: { $0.start <= sample.unix && sample.unix <= $0.end }) {
                continue
            }
            if let previous = uniqueBySecond[sample.unix],
               !Hrv.preferRetransmittedRR(sample.rrIntervalsMS, over: previous.rrIntervalsMS) {
                continue
            }
            uniqueBySecond[sample.unix] = sample
        }
        var buckets: [Int: [V18Sample]] = [:]
        var coveredSeconds: [Int: Int] = [:]
        var firstUnixByBucket: [Int: Int] = [:]
        var lastUnixByBucket: [Int: Int] = [:]
        for unix in uniqueBySecond.keys.sorted() {
            let sample = uniqueBySecond[unix]!
            let rr = sample.rrIntervalsMS.map(Double.init).filter { (300...2000).contains($0) }
            guard !rr.isEmpty else { continue }
            let bucket = unix / windowSeconds
            coveredSeconds[bucket, default: 0] += 1
            if firstUnixByBucket[bucket] == nil { firstUnixByBucket[bucket] = unix }
            lastUnixByBucket[bucket] = unix
            buckets[bucket, default: []].append(sample)
        }
        // Reject over-counted buckets whose total beat duration exceeds elapsed span by > 5%.
        for (bucket, records) in buckets {
            if let first = firstUnixByBucket[bucket], let last = lastUnixByBucket[bucket] {
                let elapsed = max(1, last - first + 1)
                let totalRRS = records.flatMap(\.rrIntervalsMS).filter { (300...2000).contains($0) }.reduce(0.0) { $0 + Double($1) } / 1000.0
                if records.count < minimumCoveredSeconds || totalRRS < minimumRRDurationSeconds || totalRRS > Double(elapsed) * 1.05 {
                    buckets.removeValue(forKey: bucket)
                    coveredSeconds.removeValue(forKey: bucket)
                }
            }
        }
        return (buckets, coveredSeconds)
    }

    /// Stress-only fallback calibration. Use the same validated RR/motion
    /// windows as the stress series, rather than requiring a separate
    /// uninterrupted 300-second daily RHR/HRV window. One vote per prior day.
    /// This never changes the nightly HRV, RHR or Recovery baseline.
    static func calibration(
        samples: [V18Sample], excluded: [(start: Int, end: Int)],
        now: Date, calendar: Calendar = .current
    ) -> Baseline? {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -14, to: today) else { return nil }
        let from = Int(start.timeIntervalSince1970)
        let until = Int(today.timeIntervalSince1970)
        let eligible = samples.filter { $0.unix >= from && $0.unix < until }
        let (buckets, _) = bucketedRR(samples: eligible, excluded: excluded)
        var byDay: [Date: [(Double, Double)]] = [:]
        for rows in buckets.values {
            guard let first = rows.first, let last = rows.last,
                  calendar.isDate(Date(timeIntervalSince1970: Double(first.unix)),
                                  inSameDayAs: Date(timeIntervalSince1970: Double(last.unix))),
                  let ln = Hrv.fromSamples(rows, rrRange: 300...2000).lnRMSSD,
                  ln.isFinite else { continue }
            let hrs = rows.map { Double($0.heartRate) }.filter { (35...220).contains($0) }
            guard hrs.count == rows.count, !hrs.isEmpty else { continue }
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(first.unix)))
            byDay[day, default: []].append((ln, Stats.mean(hrs)))
        }
        // Require multiple independent qualifying windows per day, seven prior days.
        let daily = byDay.keys.sorted().compactMap { day -> (Double, Double)? in
            guard let rows = byDay[day], rows.count >= 2 else { return nil }
            return (Stats.mean(rows.map { $0.0 }), Stats.mean(rows.map { $0.1 }))
        }
        guard daily.count >= Recovery.minBaselineDays,
              let baseline = Baseline.fromDaily(lnRMSSD: daily.map { $0.0 }, rhr: daily.map { $0.1 }),
              baseline.lnRMSSDSD.isFinite, baseline.lnRMSSDSD > 0 else { return nil }
        return baseline
    }

    /// Share of awake windows in each stress band. `excluded` drops windows
    /// inside sleep periods (for the awake split) and detected workouts (for
    /// the outside-workouts split).
    static func share(
        samples: [V18Sample],
        baseline: Baseline?,
        excluded: [(start: Int, end: Int)] = []
    ) -> StressSplit {
        guard let baseline, baseline.days >= Recovery.minBaselineDays else {
            return StressSplit(
                highPct: nil, mediumPct: nil, lowPct: nil, windows: 0,
                reason: "needs at least \(Recovery.minBaselineDays) awake-baseline days"
            )
        }
        let (buckets, coveredSecondsByBucket) = bucketedRR(samples: samples, excluded: excluded)

        var high = 0
        var medium = 0
        var low = 0
        var scored = 0
        var completeCoverage = true
        for (bucket, rr) in buckets {
            let result = Recovery.stressIndex(
                lnRMSSD: Hrv.fromSamples(rr, rrRange: 300...2000).lnRMSSD, baseline: baseline
            )
            guard let index = result.index else { continue }
            scored += 1
            if coveredSecondsByBucket[bucket] != windowSeconds { completeCoverage = false }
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
                reason: "no R-R beats in awake windows"
            )
        }
        let total = Double(scored)
        return StressSplit(
            highPct: Stats.rounded(100.0 * Double(high) / total, 1),
            mediumPct: Stats.rounded(100.0 * Double(medium) / total, 1),
            lowPct: Stats.rounded(100.0 * Double(low) / total, 1),
            windows: scored,
            reason: nil,
            durationCoverageSeconds: completeCoverage ? scored * windowSeconds : nil
        )
    }

    /// Do not infer a full elapsed stress duration from sparse RR observations.
    /// A window can still contribute an estimated stress index without a duration.
    static func scoredSeconds(_ split: StressSplit) -> Double? {
        split.durationCoverageSeconds.map(Double.init)
    }

    /// The same scored windows as `share`, but kept as an ordered per-window
    /// series for the through-the-day chart. Empty until the baseline unlocks.
    static func series(
        samples: [V18Sample],
        baseline: Baseline?,
        excluded: [(start: Int, end: Int)] = []
    ) -> [StressPoint] {
        guard let baseline, baseline.days >= Recovery.minBaselineDays else { return [] }
        let (buckets, _) = bucketedRR(samples: samples, excluded: excluded)
        var points: [StressPoint] = []
        for bucket in buckets.keys.sorted() {
            let rr = buckets[bucket]!
            let result = Recovery.stressIndex(
                lnRMSSD: Hrv.fromSamples(rr, rrRange: 300...2000).lnRMSSD, baseline: baseline
            )
            guard let index = result.index else { continue }
            // Timestamp the last accepted RR observation, not the bucket's opening boundary.
            // The live freshness guard must not age a just-completed window by up to five minutes.
            guard let measuredAt = rr.map(\.unix).max() else { continue }
            points.append(StressPoint(unix: measuredAt, index: index,
                                      unclampedScore: result.diagnostics?.unclampedScore))
        }
        return points
    }
}

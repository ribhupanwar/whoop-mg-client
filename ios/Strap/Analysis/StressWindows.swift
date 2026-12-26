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

    /// Strictly ascending unique archive rows can be reduced one wall-clock
    /// bucket at a time. Never use this path for duplicates or shuffled input:
    /// canonical selection must precede quiet/contact and RR gates there.
    private static func forEachQualifiedBucket(
        samples: [V18Sample], excluded: [(start: Int, end: Int)],
        chronological: Bool = false,
        _ accept: (Int, [V18Sample], Int?) -> Void
    ) {
        var previous: Int?
        var sortedUnique = true
        for row in samples {
            if let previous, row.unix <= previous {
                sortedUnique = false
                break
            }
            previous = row.unix
        }
        if !sortedUnique {
            // Preserve the original canonical and RR-winner rules exactly.
            let (buckets, covered) = bucketedRR(samples: samples, excluded: excluded)
            if chronological {
                for key in buckets.keys.sorted() { accept(key, buckets[key]!, covered[key]) }
            } else {
                for (key, rows) in buckets { accept(key, rows, covered[key]) }
            }
            return
        }

        // The source storage is read-only and remains shared. At most
        // windowSeconds distinct samples are owned by this working bucket.
        var currentKey: Int?
        var records: [V18Sample] = []
        records.reserveCapacity(windowSeconds)
        func flush() {
            guard let key = currentKey, let first = records.first, let last = records.last else { return }
            let elapsed = max(1, last.unix - first.unix + 1)
            let totalRRS = records.flatMap(\.rrIntervalsMS).filter { (300...2000).contains($0) }
                .reduce(0.0) { $0 + Double($1) } / 1000.0
            guard records.count >= minimumCoveredSeconds,
                  totalRRS >= minimumRRDurationSeconds,
                  totalRRS <= Double(elapsed) * 1.05 else { return }
            accept(key, records, records.count)
        }
        for sample in samples {
            guard sample.wearing, !sample.rrIntervalsMS.isEmpty else { continue }
            guard let accel = sample.dynamicAccelG, accel.isFinite,
                  (0...maxRestingAccelG).contains(accel) else { continue }
            if excluded.contains(where: { $0.start <= sample.unix && sample.unix <= $0.end }) {
                continue
            }
            let rr = sample.rrIntervalsMS.map(Double.init).filter { (300...2000).contains($0) }
            guard !rr.isEmpty else { continue }
            let key = sample.unix / windowSeconds
            if currentKey != key {
                flush()
                records.removeAll(keepingCapacity: true)
                currentKey = key
            }
            records.append(sample)
        }
        flush()
    }

    /// A calibration-only values view. The original numerical loop consumes
    /// the actual V18Sample rows; unlike scalar precomputation, its evaluation
    /// order remains the bucket dictionary's own unordered values order.
    private struct CalibrationBucketView {
        let values: AnySequence<[V18Sample]>
    }

    private static func calibrationBucketView(
        samples: [V18Sample], from: Int, until: Int,
        excluded: [(start: Int, end: Int)]
    ) -> CalibrationBucketView {
        var previous: Int?
        for row in samples {
            if let previous, row.unix <= previous {
                // Preserve the complete original fallback for duplicates or
                // out-of-order rows, including its own canonical winner.
                let eligible = samples.filter { $0.unix >= from && $0.unix < until }
                let (buckets, _) = bucketedRR(samples: eligible, excluded: excluded)
                return CalibrationBucketView(values: AnySequence(buckets.values))
            }
            previous = row.unix
        }

        // Empty arrays are internal key-order markers only; no marker is ever
        // exposed as a physiological sample. Use the SAME dictionary value
        // type, ascending insertion and deferred rejection as bucketedRR.
        var keys: [Int: [V18Sample]] = [:]
        var coveredSeconds: [Int: Int] = [:]
        var firstUnixByBucket: [Int: Int] = [:]
        var lastUnixByBucket: [Int: Int] = [:]
        var ranges: [Int: Range<Int>] = [:]
        func eligibleForBucket(_ sample: V18Sample) -> Bool {
            guard sample.wearing, !sample.rrIntervalsMS.isEmpty else { return false }
            guard let accel = sample.dynamicAccelG, accel.isFinite,
                  (0...maxRestingAccelG).contains(accel) else { return false }
            if excluded.contains(where: { $0.start <= sample.unix && sample.unix <= $0.end }) {
                return false
            }
            let rr = sample.rrIntervalsMS.map(Double.init).filter { (300...2000).contains($0) }
            return !rr.isEmpty
        }
        // Do not materialize the complete eligible archive. Bounds are
        // chronological and every integer second is present at most once.
        for index in samples.indices {
            let sample = samples[index]
            let unix = sample.unix
            if unix < from { continue }
            if unix >= until { break }
            guard eligibleForBucket(sample) else { continue }
            let bucket = unix / windowSeconds
            coveredSeconds[bucket, default: 0] += 1
            if firstUnixByBucket[bucket] == nil { firstUnixByBucket[bucket] = unix }
            lastUnixByBucket[bucket] = unix
            if let range = ranges[bucket] {
                ranges[bucket] = range.lowerBound..<(index + 1)
            } else {
                // Match the original first insertion of every candidate key.
                keys[bucket] = []
                ranges[bucket] = index..<(index + 1)
            }
        }

        // Each index range spans at most one 300-second bucket. Recreate
        // exactly its selected, chronologically ordered V18Sample rows.
        func bucketRows(_ bucket: Int) -> [V18Sample] {
            samples[ranges[bucket]!].filter(eligibleForBucket)
        }
        // Retain original rejection arithmetic and dictionary removal order,
        // including candidate keys which later fail the coverage gates.
        for (bucket, _) in keys {
            let records = bucketRows(bucket)
            if let first = firstUnixByBucket[bucket], let last = lastUnixByBucket[bucket] {
                let elapsed = max(1, last - first + 1)
                let totalRRS = records.flatMap(\.rrIntervalsMS).filter { (300...2000).contains($0) }.reduce(0.0) { $0 + Double($1) } / 1000.0
                if records.count < minimumCoveredSeconds || totalRRS < minimumRRDurationSeconds || totalRRS > Double(elapsed) * 1.05 {
                    keys.removeValue(forKey: bucket)
                    coveredSeconds.removeValue(forKey: bucket)
                }
            }
        }
        // Capture the immutable ranges and source array (shared COW storage).
        // Dictionary.Keys and Values enumerate the same key/value pairs in the
        // same order. Materialize only one actual qualified bucket per next().
        let finalRanges = ranges
        return CalibrationBucketView(values: AnySequence(keys.keys.lazy.map { bucket in
            samples[finalRanges[bucket]!].filter(eligibleForBucket)
        }))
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
        let buckets = calibrationBucketView(samples: samples, from: from, until: until, excluded: excluded)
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
        var high = 0
        var medium = 0
        var low = 0
        var scored = 0
        var completeCoverage = true
        forEachQualifiedBucket(samples: samples, excluded: excluded) { _, rr, coveredSeconds in
            let result = Recovery.stressIndex(
                lnRMSSD: Hrv.fromSamples(rr, rrRange: 300...2000).lnRMSSD, baseline: baseline
            )
            guard let index = result.index else { return }
            scored += 1
            if coveredSeconds != windowSeconds { completeCoverage = false }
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
        var points: [StressPoint] = []
        forEachQualifiedBucket(samples: samples, excluded: excluded, chronological: true) { _, rr, _ in
            let result = Recovery.stressIndex(
                lnRMSSD: Hrv.fromSamples(rr, rrRange: 300...2000).lnRMSSD, baseline: baseline
            )
            guard let index = result.index else { return }
            // Timestamp the last accepted RR observation, not the bucket's opening boundary.
            // The live freshness guard must not age a just-completed window by up to five minutes.
            guard let measuredAt = rr.map(\.unix).max() else { return }
            points.append(StressPoint(unix: measuredAt, index: index,
                                      unclampedScore: result.diagnostics?.unclampedScore))
        }
        return points
    }
}

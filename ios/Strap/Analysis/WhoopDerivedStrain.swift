import Foundation

/// Reverse-engineered WHOOP-style strain estimator, independent of legacy TRIMP.
/// Source: user's extracted Whoop.app/strain_raw_scale_lookup.json (SHA-256
/// 10CD25BF8C560D39BE83FFB31E9B73CD8F58973BDEBFD3194135D8402C828301).
/// The raw formula is derived from Ghidra functions 0x1001eecac,
/// 0x1001eed98, 0x1001eee6c and 0x1001ee9ec. Exact sample alignment and
/// boundary behavior still require device-side validation.
enum WhoopDerivedStrain {
    static let lookup: [(raw: Double, score: Double)] = {
        guard let url = Bundle.main.url(forResource: "strain_raw_scale_lookup", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([[Double]].self, from: bytes),
              rows.count == 211,
              rows.allSatisfy({ $0.count == 2 }),
              rows.first == [0, 0], rows.last == [0.70195765, 21] else {
            return []
        }
        let values = rows.map { (raw: $0[0], score: $0[1]) }
        guard zip(values, values.dropFirst()).allSatisfy({ $0.0.raw < $0.1.raw && $0.0.score < $0.1.score }) else {
            return []
        }
        return values
    }()

    static func intensity(hr: Double, restingHR: Double, maxHR: Double) -> Double? {
        guard hr.isFinite, restingHR.isFinite, maxHR.isFinite,
              restingHR > 0, maxHR > restingHR else { return nil }
        let reserve = min(1, max(0, (hr - restingHR) / (maxHR + 3 - restingHR)))
        guard reserve > 0.30 else { return 0 }
        return 16 / (1 + exp((1 - reserve) / 0.15))
    }

    /// Integrate forward to the next observed sample, capped at 3 seconds.
    /// A terminal sample has no verified next timestamp and adds no duration.
    /// Invalid and off-wrist samples break continuity; duplicate seconds
    /// are collapsed before integration.
    static func raw(_ samples: [V18Sample], restingHR: Double, maxHR: Double) -> Double? {
        guard restingHR > 0, maxHR > restingHR,
              restingHR.isFinite, maxHR.isFinite else { return nil }
        if zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix < $0.1.unix }) {
            return integrateUnique(samples, restingHR: restingHR, maxHR: maxHR)
        }
        let ordered = samples.sorted { $0.unix < $1.unix }
        var unique: [V18Sample] = []
        for sample in ordered where unique.last?.unix != sample.unix { unique.append(sample) }
        return integrateUnique(unique, restingHR: restingHR, maxHR: maxHR)
    }

    /// Equivalent to scoring the caller's existing awake-only array. On a
    /// verified canonical window, consume the filtered sequence directly.
    /// Same inclusive exclusion predicate, same adjacent pairs (including
    /// the established three-second cap across exclusions); no new resets.
    static func raw(_ samples: [V18Sample], excludingSleepPeriods sleepPeriods: [SleepPeriod],
                    restingHR: Double, maxHR: Double) -> Double? {
        guard restingHR > 0, maxHR > restingHR,
              restingHR.isFinite, maxHR.isFinite else { return nil }
        func awake(_ sample: V18Sample) -> Bool {
            !sleepPeriods.contains { $0.startUnix <= sample.unix && sample.unix <= $0.endUnix }
        }
        if zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix < $0.1.unix }) {
            return integrateUnique(samples.lazy.filter(awake), restingHR: restingHR, maxHR: maxHR)
        }
        // Arbitrary callers retain the former filter, stable sort and
        // first-record duplicate selection exactly.
        return raw(samples.filter(awake), restingHR: restingHR, maxHR: maxHR)
    }

    private static func integrateUnique<S: Sequence>(_ unique: S, restingHR: Double, maxHR: Double) -> Double?
        where S.Element == V18Sample {
        var iterator = unique.makeIterator()
        guard var current = iterator.next() else { return nil }
        var total = 0.0
        while let next = iterator.next() {
            defer { current = next }
            guard current.wearing, next.wearing,
                  (35...220).contains(current.heartRate),
                  (35...220).contains(next.heartRate),
                  let weight = intensity(hr: Double(current.heartRate),
                                         restingHR: restingHR, maxHR: maxHR) else { continue }
            let seconds = min(3, max(0, next.unix - current.unix))
            total += weight * Double(seconds) / 691200.0
        }
        return total
    }

    /// Research-only subsecond integration candidate. WHOOP 5.81.0 report
    /// identifies Q15 timing, millisecond truncation and a 3-second cap.
    /// This does NOT establish sample alignment, startup smoothing or cycle
    /// reset parity. The existing production raw/score functions are unchanged.
    static func rawSubsecondCandidate(_ samples: [V18Sample], restingHR: Double, maxHR: Double) -> Double? {
        guard restingHR.isFinite, maxHR.isFinite, restingHR > 0,
              maxHR > restingHR else { return nil }
        // Select one observation per calendar-independent device second.
        // Identical retransmissions collapse; contradictory HR, wear or
        // fractional timestamp evidence invalidates that second. Do not
        // synthesize a bridge across it.
        var rows: [Int: V18Sample] = [:]
        var conflicts = Set<Int>()
        for sample in samples {
            let second = sample.unix
            guard (0..<32768).contains(sample.header.subsecQ15) else {
                conflicts.insert(second)
                continue
            }
            if let previous = rows[second] {
                if previous.heartRate != sample.heartRate ||
                    previous.wearing != sample.wearing ||
                    previous.header.subsecQ15 != sample.header.subsecQ15 {
                    conflicts.insert(second)
                }
            } else {
                rows[second] = sample
            }
        }
        let seconds = Set(rows.keys).union(conflicts).sorted()
        guard !seconds.isEmpty else { return nil }
        var total = 0.0
        for (left, right) in zip(seconds, seconds.dropFirst()) {
            guard !conflicts.contains(left), !conflicts.contains(right),
                  let a = rows[left], let b = rows[right],
                  a.wearing, b.wearing,
                  (35...220).contains(a.heartRate), (35...220).contains(b.heartRate),
                  let weight = intensity(hr: Double(a.heartRate), restingHR: restingHR, maxHR: maxHR)
            else { continue }
            // Compute from integer ticks instead of subtracting large epoch
            // Doubles. Clip before multiplying; no terminal duration invented.
            let ticks = Int64(right - left) * 32768
                + Int64(b.header.subsecQ15 - a.header.subsecQ15)
            let bounded = min(Int64(3 * 32768), max(0, ticks))
            let milliseconds = bounded * 1000 / 32768
            total += weight * (Double(milliseconds) / 1000) / 691200.0
        }
        return total
    }

    /// Research-only centered percentile window recovered from WHOOP 5.81.0.
    /// No production callers; caller must compare paired sessions and preserve
    /// cycle ownership. Strict mode intentionally delays output by 30 samples.
    /// Invalid/nonmonotonic observations are refused rather than silently sorted.
    static func smoothedHeartRatesCandidate(timestamps: [Double], heartRates: [Double],
                                             progressive: Bool = false) -> [Double]? {
        let n = heartRates.count
        guard timestamps.count == n, timestamps.allSatisfy({ $0.isFinite }),
              heartRates.allSatisfy({ $0.isFinite && (35...220).contains($0) }),
              zip(timestamps, timestamps.dropFirst()).allSatisfy({ $0.0 < $0.1 })
        else { return nil }
        let k = progressive ? min(30, max(3, n / 2)) : 30
        var output: [Double] = []
        output.reserveCapacity(max(0, n - k))
        for i in 0..<max(0, n - k) {
            var lo = max(0, i - 30)
            var hi = min(n, i + 30)
            // The reported first-gap split can substitute post-gap readings
            // for pre-gap samples. Keep the candidate local to i instead:
            // never borrow physiological evidence across a missing interval.
            if i > lo {
                for j in lo..<i where timestamps[j + 1] - timestamps[j] >= 30 { lo = j + 1 }
            }
            if i + 1 < hi {
                for j in i..<(hi - 1) where timestamps[j + 1] - timestamps[j] >= 30 {
                    hi = j + 1; break
                }
            }
            let values = heartRates[lo..<hi].sorted()
            let pos = Double(values.count - 1) * 0.25
            let lower = Int(pos)
            let upper = min(values.count - 1, lower + 1)
            output.append(values[lower] + (pos - Double(lower)) * (values[upper] - values[lower]))
        }
        return output
    }

    /// Score only finalized, smoothed, observed intervals; no extrapolated
    /// terminal duration or cross-gap integration. No daily reset change.
    static func smoothedRawCandidate(timestamps: [Double], heartRates: [Double],
                                      restingHR: Double, maxHR: Double,
                                      progressive: Bool = false) -> Double? {
        guard restingHR.isFinite, maxHR.isFinite, restingHR > 0, maxHR > restingHR,
              let smooth = smoothedHeartRatesCandidate(timestamps: timestamps,
                  heartRates: heartRates, progressive: progressive),
              !smooth.isEmpty else { return nil }
        var raw = 0.0
        for i in smooth.indices {
            let dt = timestamps[i + 1] - timestamps[i]
            guard dt < 30, let weight = intensity(hr: smooth[i], restingHR: restingHR, maxHR: maxHR) else { continue }
            raw += weight * (floor(min(3, dt) * 1000) / 1000) / 691200
        }
        return raw
    }

    /// Midpoint classification (not linear interpolation). Boundary tie
    /// behavior follows the closest table entry, with ties selecting lower.
    static func display(raw: Double) -> Double? {
        guard raw.isFinite, raw >= 0, !lookup.isEmpty else { return nil }
        if raw >= lookup[lookup.count - 1].raw { return 21 }
        var low = 0, high = lookup.count - 1
        while low < high {
            let middle = (low + high) / 2
            if lookup[middle].raw < raw { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return lookup[0].score }
        let left = lookup[low - 1], right = lookup[low]
        return raw <= (left.raw + right.raw) / 2 ? left.score : right.score
    }

    /// Convert display score (0.0 to 21.0) back to raw integrated strain.
    static func raw(forScore score: Double) -> Double? {
        guard score.isFinite, !lookup.isEmpty else { return nil }
        let clamped = min(21.0, max(0.0, score))
        let index = min(lookup.count - 1, max(0, Int((clamped * 10).rounded())))
        return lookup[index].raw
    }

    /// Incremental step for live stream accumulation.
    /// Delta seconds is capped at 3 seconds per WHOOP 5.80.2 staleHeartRateInterval.
    static func accumulateStep(currentRaw: Double, hr: Double, deltaSeconds: Double, restingHR: Double, maxHR: Double) -> Double {
        guard let weight = intensity(hr: hr, restingHR: restingHR, maxHR: maxHR) else { return currentRaw }
        let dt = min(3.0, max(0.0, deltaSeconds))
        return currentRaw + weight * dt / 691200.0
    }

    /// Reconcile batch strain with the live accumulator without summing
    /// potentially overlapping history. A different day owns no live carryover,
    /// and an authoritative full-day canonical recomputation may adjust live
    /// state downward if repaired sleep/archive bounds lowered today's batch.
    static func reconcileLive(
        batch: Double,
        liveDateKey: String,
        todayKey: String,
        raw liveRaw: Double,
        score liveScore: Double?,
        authoritativeBatch: Bool = false,
        coverageEndExclusive: Int? = nil,
        lastLiveUnix: Int? = nil
    ) -> (raw: Double, score: Double)? {
        guard batch.isFinite, (0...21).contains(batch),
              let batchRaw = raw(forScore: batch) else { return nil }
        var mergedRaw = batchRaw
        // Canonical authority is relative to the saved day. Live HR may
        // have advanced while that snapshot was being analyzed.
        let coversTail = lastLiveUnix.map { (coverageEndExclusive ?? Int.min) > $0 } ?? true
        if liveDateKey == todayKey && !(authoritativeBatch && coversTail) {
            if liveRaw.isFinite, liveRaw >= 0 {
                mergedRaw = max(mergedRaw, liveRaw)
            }
            // Repair an already inconsistent live display without repeatedly
            // rounding a correctly represented raw integral up to its midpoint.
            if let prior = liveScore, prior.isFinite, (0...21).contains(prior),
               let represented = display(raw: mergedRaw), represented < prior,
               let priorRaw = raw(forScore: prior) {
                mergedRaw = max(mergedRaw, priorRaw)
            }
        }
        guard let score = display(raw: mergedRaw) else { return nil }
        return (raw: mergedRaw, score: score)
    }

    static func score(_ samples: [V18Sample], restingHR: Double, maxHR: Double) -> Double? {
        guard let value = raw(samples, restingHR: restingHR, maxHR: maxHR) else { return nil }
        return display(raw: value)
    }

    static func score(_ samples: [V18Sample], excludingSleepPeriods sleepPeriods: [SleepPeriod],
                      restingHR: Double, maxHR: Double) -> Double? {
        guard let value = raw(samples, excludingSleepPeriods: sleepPeriods,
                              restingHR: restingHR, maxHR: maxHR) else { return nil }
        return display(raw: value)
    }
}

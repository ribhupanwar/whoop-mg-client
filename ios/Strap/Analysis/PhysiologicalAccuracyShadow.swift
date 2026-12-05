import Foundation

/// Research-only alternative to fixed RR rejection. Inspired by robust
/// adaptive artifact detection, NOT a validated Lipponen/Systole port.
/// No reconstructed or corrected beats; no production call sites.
enum AdaptiveHRVShadow {
    struct Beat {
        let rrMS: Double
        let continuous: Bool
    }
    struct Result: Equatable {
        let accepted: Int
        let rejected: Int
        let pairs: Int
        let rmssdMS: Double?
    }
    static func evaluate(_ beats: [Beat]) -> Result {
        var runs: [[Double]] = []
        var run: [Double] = []
        func flush() { if !run.isEmpty { runs.append(run); run.removeAll(keepingCapacity: true) } }
        for beat in beats {
            if !beat.continuous { flush() }
            guard beat.rrMS.isFinite, (300...2000).contains(beat.rrMS) else { flush(); continue }
            run.append(beat.rrMS)
        }
        flush()
        var accepted = 0, pairs = 0
        var squared = 0.0
        for values in runs {
            var previous: Double?
            for i in values.indices {
                let local = Array(values[max(0, i - 45)...min(values.count - 1, i + 45)])
                let center = Stats.median(local)
                let mad = Stats.median(local.map { abs($0 - center) })
                // Provisional robust threshold, intentionally bounded; evaluate
                // against synthetic ectopy and actual paired ECG before adoption.
                let gate = min(0.35 * center, max(0.08 * center, 5.2 * 1.4826 * mad))
                guard abs(values[i] - center) <= gate else { previous = nil; continue }
                accepted += 1
                if let previous {
                    let d = values[i] - previous
                    squared += d * d; pairs += 1
                }
                previous = values[i]
            }
        }
        return Result(accepted: accepted, rejected: beats.count - accepted, pairs: pairs,
                      rmssdMS: accepted >= 20 && pairs > 0 ? sqrt(squared / Double(pairs)) : nil)
    }
}

/// Frozen-baseline retrospective CUSUM experiment. The caller supplies
/// qualified unique nights in the same metric/unit. No illness inference,
/// automatic calibration or background updates.
enum PhysiologicalDriftShadow {
    struct Observation: Equatable {
        let day: String
        let value: Double
    }
    enum Status: String, Equatable { case insufficient, stable, drift }
    struct Result: Equatable {
        let status: Status
        let baselineCount: Int
        let scoredCount: Int
        let median: Double?
        let sigma: Double?
        let firstDriftDay: String?
    }

    static func evaluate(_ observations: [Observation], baselineCount: Int = 28,
                         sigmaFloor: Double) -> Result {
        let groups = Dictionary(grouping: observations.filter {
            !$0.day.isEmpty && $0.value.isFinite && abs($0.value) <= 1_000_000
        }, by: \.day)
        let rows = groups.values.compactMap { group -> Observation? in
            guard let first = group.first, group.allSatisfy({ $0 == first }) else { return nil }
            return first
        }.sorted { $0.day < $1.day }
        guard (14...120).contains(baselineCount), sigmaFloor.isFinite, sigmaFloor >= 1e-6,
              rows.count > baselineCount else {
            return Result(status: .insufficient, baselineCount: 0, scoredCount: 0,
                          median: nil, sigma: nil, firstDriftDay: nil)
        }
        let baseline = rows.prefix(baselineCount).map(\.value)
        let center = Stats.median(baseline)
        let sigma = max(sigmaFloor, 1.4826 * Stats.median(baseline.map { abs($0 - center) }))
        var positive = 0.0, negative = 0.0
        var firstDrift: String?
        for row in rows.dropFirst(baselineCount) {
            let z = (row.value - center) / sigma
            positive = max(0, positive + z - 0.5)
            negative = max(0, negative - z - 0.5)
            // Latch first alert even if subsequent measurements normalize.
            if firstDrift == nil && max(positive, negative) >= 4.5 { firstDrift = row.day }
        }
        return Result(status: firstDrift == nil ? .stable : .drift, baselineCount: baselineCount,
                      scoredCount: rows.count - baselineCount, median: center, sigma: sigma,
                      firstDriftDay: firstDrift)
    }
}

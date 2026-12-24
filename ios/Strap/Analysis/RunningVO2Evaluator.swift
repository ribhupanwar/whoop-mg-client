import Foundation

enum RunningVO2HRSource: String, Codable, Equatable {
    case bandV18 = "band_v18"
    case watchMeanHR = "watch_mean_hr"
}

enum RunningVO2RejectionReason: String, Codable, Equatable {
    case insufficientDuration = "insufficient_duration"
    case insufficientDistance = "insufficient_distance"
    case nonSteadyPauses = "non_steady_pauses"
    case insufficientGPSFixes = "insufficient_gps_fixes"
    case poorGPSAccuracy = "poor_gps_accuracy"
    case nonSteadyPace = "non_steady_pace"
    case missingElevation = "missing_elevation"
    case steepNetGrade = "steep_net_grade"
    case hillyTerrain = "hilly_terrain"
    case missingHeartRate = "missing_heart_rate"
    case insufficientHRCoverage = "insufficient_hr_coverage"
    case missingPhysiologicalAnchors = "missing_physiological_anchors"
    case outOfPhysiologicalRange = "out_of_physiological_range"
}

/// Qualified per-run VO₂max estimate with full provenance.
/// Persisted only when a run passes all GPS, elevation, heart-rate, and
/// steady-state gates and `Hrv.runningVO2Estimate` returns a valid value.
struct RunningVO2Observation: Codable, Equatable, Identifiable {
    let runID: UUID
    let unix: Int
    let value: Double
    let method: String
    let hrSource: RunningVO2HRSource
    let speedMetersPerSecond: Double
    let meanHeartRate: Double
    let restingHeartRate: Double
    let maxHeartRate: Double
    let reserveFraction: Double
    let durationSeconds: Int
    let distanceMeters: Double
    let netGrade: Double
    let meanAbsoluteGrade: Double
    let hrSampleCount: Int
    let hrCoverageFraction: Double
    let splitPaceCV: Double?
    let evaluatedAtUnix: Int

    var id: UUID { runID }
}

struct RunningVO2Evaluation: Equatable {
    let observation: RunningVO2Observation?
    let rejectionReason: RunningVO2RejectionReason?
}

struct RunningVO2TrendSnapshot: Equatable {
    let value: Double
    let qualifiedRuns: Int
    let distinctDays: Int
    let latestUnix: Int
}

/// Evidence-gated GPS + HR running VO₂max evaluator.
///
/// Enforces steady-state running prerequisites (GPS accuracy, distance,
/// moving ratio, split pace stability, verified elevation/grade, and
/// time-aligned heart-rate coverage) before delegating to the pinned
/// `Hrv.runningVO2Estimate` (ACSM metabolic equation + %HRR extrapolation)
/// and `Hrv.runningVO2Trend` (30-day median across >= 3 distinct days).
enum RunningVO2Evaluator {
    static let methodID = "acsm_hrr_steady_run_v2"

    static let minDurationSeconds = 360
    static let minDistanceMeters = 1000.0
    static let minMovingFraction = 0.85
    static let minGPSFixes = 10
    static let minGPSCoverageFraction = 0.75
    static let maxMedianHorizontalAccuracyMeters = 25.0
    static let maxSplitPaceCV = 0.12
    static let minElevationFixes = 10
    static let minElevationCoverageFraction = 0.50
    static let maxVerticalAccuracyMeters = 25.0
    static let maxAbsNetGrade = 0.02
    static let maxMeanAbsoluteGrade = 0.04
    static let elevationStepDeadbandMeters = 1.0
    static let minBandHRSamples = 270
    static let minWatchHRSamples = 30
    static let minHRCoverageFraction = 0.75
    static let warmupExclusionSeconds = 120
    static let warmupExclusionMinDurationSeconds = 480
    static let warmupExclusionMinRemainingSamples = 240

    static func evaluate(
        run: GPSRunRecord,
        bandHeartRates: [(unix: Int, bpm: Int)],
        restingHR: Double?,
        maxHR: Double?,
        nowUnix: Int = Int(Date().timeIntervalSince1970)
    ) -> RunningVO2Evaluation {
        guard run.movingSeconds >= minDurationSeconds else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .insufficientDuration)
        }
        guard run.distanceMeters.isFinite, run.distanceMeters >= minDistanceMeters else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .insufficientDistance)
        }

        let wallClockSeconds = run.endedAt.timeIntervalSince(run.startedAt)
        let start = run.startedAt.timeIntervalSince1970
        let end = run.endedAt.timeIntervalSince1970
        guard start > 0, end.rounded(.down) <= Double(nowUnix),
              Int(exactly: end.rounded(.up)) != nil,
              wallClockSeconds > 0, Double(run.movingSeconds) <= wallClockSeconds.rounded(.up),
              Double(run.movingSeconds) / wallClockSeconds >= minMovingFraction else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .nonSteadyPauses)
        }

        // GPS track quality gates.
        let fixes = run.route.filter {
            (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude)
                && $0.unix >= start && $0.unix <= end
                && $0.accuracyMeters.isFinite && $0.accuracyMeters > 0
        }
        let validFixes = consistentValues(fixes, by: \.unix).sorted { $0.unix < $1.unix }

        guard validFixes.count >= minGPSFixes else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .insufficientGPSFixes)
        }
        if let firstFix = validFixes.first, let lastFix = validFixes.last {
            let span = max(0, lastFix.unix - firstFix.unix)
            guard span >= Double(run.movingSeconds) * minGPSCoverageFraction else {
                return RunningVO2Evaluation(observation: nil, rejectionReason: .insufficientGPSFixes)
            }
        }
        guard let medianAccuracy = median(validFixes.map(\.accuracyMeters)),
              medianAccuracy <= maxMedianHorizontalAccuracyMeters else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .poorGPSAccuracy)
        }

        // Steady-state pace stability check (rejects high-variance intervals).
        let splitCV = splitPaceCoefficientOfVariation(run.splitSeconds)
        if let splitCV, splitCV > maxSplitPaceCV {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .nonSteadyPace)
        }

        // Verified elevation and grade gates.
        let elevationFixes = validFixes.filter { fix in
            guard let alt = fix.altitudeMeters, alt.isFinite else { return false }
            if let vAcc = fix.verticalAccuracyMeters {
                return vAcc.isFinite && vAcc >= 0 && vAcc <= maxVerticalAccuracyMeters
            }
            return true
        }
        guard elevationFixes.count >= minElevationFixes,
              Double(elevationFixes.count) / Double(validFixes.count) >= minElevationCoverageFraction else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .missingElevation)
        }
        let edgeCount = min(3, elevationFixes.count)
        guard let startAlt = median(elevationFixes.prefix(edgeCount).compactMap(\.altitudeMeters)),
              let endAlt = median(elevationFixes.suffix(edgeCount).compactMap(\.altitudeMeters)) else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .missingElevation)
        }
        let netGrade = (endAlt - startAlt) / run.distanceMeters
        guard netGrade.isFinite, abs(netGrade) <= maxAbsNetGrade else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .steepNetGrade)
        }
        let totalVerticalChange = cumulativeVerticalChange(elevationFixes.compactMap(\.altitudeMeters))
        let meanAbsGrade = totalVerticalChange / run.distanceMeters
        guard meanAbsGrade.isFinite, meanAbsGrade <= maxMeanAbsoluteGrade else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .hillyTerrain)
        }

        // Reliable heart-rate evidence: prefer time-aligned band HR, else Watch
        // summary mean HR with verified sample count and duration coverage.
        // Never fabricate mean HR from a single `lastHeartRate` snapshot.
        let resolvedHR = resolveHeartRate(run: run, bandHeartRates: bandHeartRates)
        guard let hr = resolvedHR.resolved else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: resolvedHR.rejection)
        }

        guard let restingHR, let maxHR,
              restingHR.isFinite, maxHR.isFinite,
              maxHR > restingHR + 40 else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .missingPhysiologicalAnchors)
        }

        let speedMPS = run.distanceMeters / Double(run.movingSeconds)
        guard let vo2 = Hrv.runningVO2Estimate(
            speedMetersPerSecond: speedMPS,
            meanHR: hr.meanHR,
            restingHR: restingHR,
            maxHR: maxHR,
            durationSeconds: Double(run.movingSeconds),
            grade: netGrade
        ) else {
            return RunningVO2Evaluation(observation: nil, rejectionReason: .outOfPhysiologicalRange)
        }

        let reserveFraction = (hr.meanHR - restingHR) / (maxHR - restingHR)
        let obs = RunningVO2Observation(
            runID: run.id,
            unix: Int(run.endedAt.timeIntervalSince1970.rounded()),
            value: vo2,
            method: methodID,
            hrSource: hr.source,
            speedMetersPerSecond: speedMPS,
            meanHeartRate: hr.meanHR,
            restingHeartRate: restingHR,
            maxHeartRate: maxHR,
            reserveFraction: reserveFraction,
            durationSeconds: run.movingSeconds,
            distanceMeters: run.distanceMeters,
            netGrade: netGrade,
            meanAbsoluteGrade: meanAbsGrade,
            hrSampleCount: hr.sampleCount,
            hrCoverageFraction: hr.coverageFraction,
            splitPaceCV: splitCV,
            evaluatedAtUnix: nowUnix
        )
        return RunningVO2Evaluation(observation: obs, rejectionReason: nil)
    }

    static func trend(
        from runs: [GPSRunRecord],
        nowUnix: Int = Int(Date().timeIntervalSince1970),
        windowDays: Int = 30
    ) -> RunningVO2TrendSnapshot? {
        let observations = qualifiedObservations(from: runs, nowUnix: nowUnix)
        return trend(from: observations, nowUnix: nowUnix, windowDays: windowDays)
    }

    static func trend(
        from observations: [RunningVO2Observation],
        nowUnix: Int = Int(Date().timeIntervalSince1970),
        windowDays: Int = 30
    ) -> RunningVO2TrendSnapshot? {
        guard nowUnix > 0, windowDays > 0, windowDays <= Int.max / 86_400 else { return nil }
        let cutoff = nowUnix - windowDays * 86_400
        let inWindow = qualified(observations, nowUnix: nowUnix).filter { $0.unix >= cutoff }
        let pairs = inWindow.map { (unix: $0.unix, value: $0.value) }
        guard let value = Hrv.runningVO2Trend(pairs, nowUnix: nowUnix, windowDays: windowDays),
              let latestUnix = inWindow.map(\.unix).max() else {
            return nil
        }
        let distinctDays = Set(inWindow.map { $0.unix / 86_400 }).count
        return RunningVO2TrendSnapshot(
            value: value,
            qualifiedRuns: inWindow.count,
            distinctDays: distinctDays,
            latestUnix: latestUnix
        )
    }

    static func qualifiedObservations(from runs: [GPSRunRecord], nowUnix: Int) -> [RunningVO2Observation] {
        let matching = runs.compactMap { run -> RunningVO2Observation? in
            guard let obs = run.vo2Observation, obs.runID == run.id,
                  obs.durationSeconds == run.movingSeconds, obs.distanceMeters == run.distanceMeters,
                  Double(obs.unix) == run.endedAt.timeIntervalSince1970.rounded() else { return nil }
            return obs
        }
        return qualified(matching, nowUnix: nowUnix)
    }

    private static func qualified(_ observations: [RunningVO2Observation], nowUnix: Int) -> [RunningVO2Observation] {
        consistentValues(observations, by: \.runID).filter {
            $0.method == methodID && $0.unix > 0 && $0.unix <= nowUnix && (20...85).contains($0.value)
        }
    }

    // Replays contribute once. Contradictions have no deterministic winner.
    private static func consistentValues<T: Equatable, Key: Hashable>(
        _ items: [T], by key: KeyPath<T, Key>
    ) -> [T] {
        Dictionary(grouping: items, by: { $0[keyPath: key] }).values.compactMap { group in
            guard let first = group.first, group.allSatisfy({ $0 == first }) else { return nil }
            return first
        }
    }

    // MARK: - Private helpers

    private struct ResolvedHR {
        let meanHR: Double
        let source: RunningVO2HRSource
        let sampleCount: Int
        let coverageFraction: Double
    }

    private static func resolveHeartRate(
        run: GPSRunRecord,
        bandHeartRates: [(unix: Int, bpm: Int)]
    ) -> (resolved: ResolvedHR?, rejection: RunningVO2RejectionReason) {
        let startUnix = Int(run.startedAt.timeIntervalSince1970.rounded(.up))
        let endUnix = Int(run.endedAt.timeIntervalSince1970.rounded(.up))
        var seconds: [Int: Int] = [:]
        for (unix, bpm) in bandHeartRates where unix >= startUnix && unix < endUnix && (40...230).contains(bpm) {
            // Zero marks disputed seconds permanently, even on a third replay.
            seconds[unix] = seconds[unix].map { $0 == bpm ? bpm : 0 } ?? bpm
        }
        let validBand = seconds.compactMap { unix, bpm -> (unix: Int, bpm: Int)? in
            bpm == 0 ? nil : (unix, bpm)
        }

        if !validBand.isEmpty {
            let coverage = min(1.0, Double(validBand.count) / Double(run.movingSeconds))
            if validBand.count >= minBandHRSamples && coverage >= minHRCoverageFraction {
                let steadySamples: [(unix: Int, bpm: Int)]
                if run.movingSeconds >= warmupExclusionMinDurationSeconds {
                    let steadyCutoff = startUnix + warmupExclusionSeconds
                    let postWarmup = validBand.filter { $0.unix >= steadyCutoff }
                    steadySamples = postWarmup.count >= warmupExclusionMinRemainingSamples ? postWarmup : validBand
                } else {
                    steadySamples = validBand
                }
                let meanHR = Double(steadySamples.reduce(0) { $0 + $1.bpm }) / Double(steadySamples.count)
                return (
                    ResolvedHR(
                        meanHR: meanHR,
                        source: .bandV18,
                        sampleCount: validBand.count,
                        coverageFraction: coverage
                    ),
                    .missingHeartRate
                )
            }
        }

        if let watch = run.watchMetrics,
           let meanHR = watch.meanHeartRate,
           meanHR.isFinite, (40...230).contains(meanHR),
           let count = watch.heartRateSampleCount,
           let coverageSeconds = watch.heartRateCoverageSeconds,
           coverageSeconds.isFinite, coverageSeconds <= run.endedAt.timeIntervalSince(run.startedAt).rounded(.up) {
            let coverage = min(1.0, max(0, coverageSeconds) / Double(run.movingSeconds))
            if count >= minWatchHRSamples && coverage >= minHRCoverageFraction {
                return (
                    ResolvedHR(
                        meanHR: meanHR,
                        source: .watchMeanHR,
                        sampleCount: count,
                        coverageFraction: coverage
                    ),
                    .missingHeartRate
                )
            }
            return (nil, .insufficientHRCoverage)
        }

        if !validBand.isEmpty {
            return (nil, .insufficientHRCoverage)
        }
        return (nil, .missingHeartRate)
    }

    private static func splitPaceCoefficientOfVariation(_ splits: [Int]) -> Double? {
        let valid = splits.filter { $0 > 0 }.map(Double.init)
        guard valid.count >= 2 else { return nil }
        let mean = valid.reduce(0, +) / Double(valid.count)
        guard mean > 0 else { return nil }
        let variance = valid.reduce(0.0) { $0 + pow($1 - mean, 2) } / Double(valid.count)
        return sqrt(variance) / mean
    }

    private static func cumulativeVerticalChange(_ altitudes: [Double]) -> Double {
        guard var anchor = altitudes.first else { return 0 }
        var total = 0.0
        for alt in altitudes.dropFirst() {
            let delta = abs(alt - anchor)
            if delta >= elevationStepDeadbandMeters {
                total += delta
                anchor = alt
            }
        }
        return total
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }
}

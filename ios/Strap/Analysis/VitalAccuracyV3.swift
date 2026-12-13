import Foundation

/// Independent, diagnostic-only HRV and respiration candidates. No value from
/// this report is fed into Recovery or Health Monitor until paired validation.
enum VitalAccuracyV3 {
    struct HRV: Encodable {
        let qualifyingWindows: Int
        let medianRMSSD: Double?
        let stageLateQualityRMSSD: Double?
    }

    static func hrv(_ windows: [RecoveryDiagnostics.HRVWindowEvidence],
                    start: Int, end: Int, stageComplete: Bool) -> HRV {
        guard end > start else { return HRV(qualifyingWindows: 0, medianRMSSD: nil, stageLateQualityRMSSD: nil) }
        let eligible = windows.filter {
            $0.startUnix >= start && $0.endUnixExclusive <= end
                && $0.endUnixExclusive > $0.startUnix
                && $0.endUnixExclusive - $0.startUnix <= 300
                && $0.observedSeconds <= $0.endUnixExclusive - $0.startUnix
                && $0.eligibleQuietSeconds >= 150
                && $0.eligibleQuietSeconds <= $0.observedSeconds
                && $0.cleanBeats <= $0.rawBeats
                && $0.productionBucketGate == "qualifies_primary_bucket"
                && ($0.rrDurationCoverage ?? 0) >= 0.65
                && ($0.rrDurationCoverage ?? 2) <= 1.05
                && $0.observedSeconds >= 150
                && $0.estimatedWakeSeconds * 10 <= $0.observedSeconds
                && $0.cleanBeats >= 21
                && ($0.candidateRMSSD.map { $0.isFinite && $0 > 0 } ?? false)
        }
        // Replayed/overlapping windows must not inflate nightly support.
        // Prefer the highest quiet coverage for identical intervals.
        let ordered = eligible.sorted {
            if $0.startUnix != $1.startUnix { return $0.startUnix < $1.startUnix }
            if $0.endUnixExclusive != $1.endUnixExclusive { return $0.endUnixExclusive < $1.endUnixExclusive }
            if $0.eligibleQuietSeconds != $1.eligibleQuietSeconds { return $0.eligibleQuietSeconds > $1.eligibleQuietSeconds }
            return $0.cleanBeats > $1.cleanBeats
        }
        var selected: [RecoveryDiagnostics.HRVWindowEvidence] = []
        for item in ordered where selected.last.map({ $0.endUnixExclusive <= item.startUnix }) ?? true {
            selected.append(item)
        }
        let values = selected.compactMap(\.candidateRMSSD)
        guard values.count >= 3 else {
            return HRV(qualifyingWindows: values.count, medianRMSSD: nil, stageLateQualityRMSSD: nil)
        }
        // Exploratory weights, not WHOOP weights. Never learn against a single night.
        var weighted = 0.0, weight = 0.0
        if stageComplete {
            for w in selected {
                guard let value = w.candidateRMSSD, w.rawBeats > 0 else { continue }
                let progress = min(1, max(0, (Double(w.startUnix - start) + Double(w.endUnixExclusive - w.startUnix) / 2) / Double(end - start)))
                let deepFraction = min(1, Double(w.estimatedDeepSeconds) / Double(w.observedSeconds))
                let quality = min(1, Double(w.cleanBeats) / Double(w.rawBeats))
                let factor = (1 + progress) * (1 + deepFraction) * quality
                weighted += value * factor
                weight += factor
            }
        }
        return HRV(qualifyingWindows: values.count, medianRMSSD: Stats.median(values),
                   stageLateQualityRMSSD: weight > 0 ? weighted / weight : nil)
    }

    struct Window: Encodable {
        let startUnix: Int
        let endUnixExclusive: Int
        let beats: Int
        let spanSeconds: Int
        let beatSeconds: Double
        let rpm: Double?
        let concentration: Double?
        let reason: String?
    }

    /// Fixed wall-clock window. No synthetic replacement beats; if a step
    /// looks like an artifact, reject the window instead of compressing time.
    static func window(_ samples: [V18Sample], start: Int, end: Int) -> Window {
        let length = end - start
        let runs = Respiration.beatSegments(samples.filter { start <= $0.unix && $0.unix < end })
        let run = runs.max(by: { $0.count < $1.count }) ?? []
        let span = run.first.flatMap { a in run.last.map { $0.unix - a.unix + 1 } } ?? 0
        let beats = run.map { Double($0.rr) }
        let duration = beats.reduce(0, +) / 1000
        func result(_ reason: String?, _ rpm: Double? = nil, _ concentration: Double? = nil) -> Window {
            Window(startUnix: start, endUnixExclusive: end, beats: beats.count,
                   spanSeconds: span, beatSeconds: duration, rpm: rpm, concentration: concentration, reason: reason)
        }
        guard (40...60).contains(length), span >= Int(ceil(0.8 * Double(length))),
              duration >= 0.8 * Double(length), duration >= 0.8 * Double(span),
              duration <= 1.05 * Double(span), beats.count >= 30,
              Set(run.map(\.unix)).count == span else { return result("insufficient contiguous beat-time coverage") }
        guard beats.allSatisfy({ (300...2000).contains($0) }),
              zip(beats.dropFirst(), beats).allSatisfy({ abs($0.0 - $0.1) < 200 })
        else { return result("artifact step or implausible interval") }
        guard Stats.populationStdev(beats) >= 1 else { return result("no measurable modulation") }
        // Reconstructed beat times are not native beat timestamps.
        var elapsed = 0.0
        let times = beats.map { beat -> Double in elapsed += beat / 1000; return elapsed }
        let grid = Respiration.resampleBeatTimes(times, values: beats.map { Int($0) })
        let n = grid.count
        guard n >= 120 else { return result("insufficient resampled points") }
        let mean = Stats.mean(grid), mid = Double(n - 1) / 2
        var xy = 0.0, xx = 0.0
        for i in grid.indices {
            let x = Double(i) - mid
            xy += x * (grid[i] - mean); xx += x * x
        }
        guard xx > 0 else { return result("invalid trend") }
        let slope = xy / xx
        let signal = grid.indices.map { i in
            (grid[i] - mean - slope * (Double(i) - mid)) * (0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(n - 1)))
        }
        let upper = min(0.5, 500 / Stats.median(beats))
        var powers: [(hz: Double, raw: Double, weighted: Double)] = []
        var f = 0.10
        while f <= upper + 1e-9 {
            var real = 0.0, imaginary = 0.0
            for i in signal.indices {
                let phase = 2 * Double.pi * f * Double(i) / Respiration.resampleHz
                real += signal[i] * cos(phase); imaginary += signal[i] * sin(phase)
            }
            let power = real * real + imaginary * imaginary
            powers.append((f, power, power * f * f))
            f += 0.005
        }
        guard let raw = powers.max(by: { $0.raw < $1.raw }),
              let peak = powers.max(by: { $0.weighted < $1.weighted }),
              peak.hz > 0.105, peak.hz + 0.005 <= upper + 1e-9,
              (8.0...25.0).contains(peak.hz * 60),
              abs(raw.hz - peak.hz) * 60 <= 2 else { return result("ambiguous or out-of-band spectral peak") }
        let total = powers.reduce(0.0) { $0 + $1.weighted }
        guard total.isFinite, total > 0 else { return result("no spectral power") }
        let concentration = powers.filter { abs($0.hz - peak.hz) <= 0.025 + 1e-9 }
            .reduce(0.0) { $0 + $1.weighted } / total
        guard concentration >= 0.30 else { return result("diffuse spectral power", nil, concentration) }
        return result(nil, peak.hz * 60, concentration)
    }

    struct FusionWindow: Encodable {
        let endUnixExclusive: Int
        let opticalRPM: Double
        let rr: Window
        let agreed: Bool
        let morphology: V26PulseMorphologySummary?
    }
    struct Report: Encodable {
        let method = "research-v3; reconstructed RR timing, not native beat timestamps"
        let hrv: HRV
        let respiratoryWindows: [Window]
        let agreeingRRWindows: Int
        let rrCandidateRPM: Double?
        let opticalObservedSeconds: Int
        let opticalUsableSeconds: Int
        let opticalCoverageTruncated: Bool
        let opticalCoverageScope = "latest historical drain only; not persistent full-night archive"
        let alignedOpticalWindows: [FusionWindow]
        let agreeingOpticalWindows: Int
        let fusedCandidateRPM: Double?
        let phase5Respiration: RespirationV4Evidence.Result?
        let phase5OxygenQuality: OxygenHighSignalEvidence?
        let phase5OpticalPolicy = "V26 fusion remains separate; no automatic blend into V4"
    }

    static func consensus(_ rates: [Double], attempts: Int, minimum: Int,
                          fraction: Double) -> (Int, Double?) {
        let valid = rates.filter { $0.isFinite && (8...25).contains($0) }
        guard !valid.isEmpty, attempts >= valid.count, attempts > 0 else { return (0, nil) }
        let center = Stats.median(valid)
        let agreeing = valid.filter { abs($0 - center) <= 2 }
        guard agreeing.count >= minimum, Double(agreeing.count) / Double(attempts) >= fraction
        else { return (agreeing.count, nil) }
        return (agreeing.count, Stats.rounded(Stats.median(agreeing), 1))
    }

    static func evaluate(samples: [V18Sample], session: SleepSession,
                         optical: V26RespiratoryEvidence,
                         hrvWindows: [RecoveryDiagnostics.HRVWindowEvidence]) -> Report {
        let start = session.startUnix, end = session.endUnix
        let validNight = end > start && end - start <= 86400
        // A bounded sleep-night index avoids repeatedly scanning every stage
        // segment for each sample and every sample for each optical burst.
        var sleepMask = [Bool](repeating: false, count: validNight ? end - start : 0)
        if validNight {
            for segment in session.staging.segments where segment.stage != .wake {
                let lo = max(start, segment.startUnix), hi = min(end, segment.endUnix)
                guard lo < hi else { continue }
                for t in lo..<hi { sleepMask[t - start] = true }
            }
        }
        let sleepRows = validNight ? samples.filter { row in
            row.unix >= start && row.unix < end && row.wearing && sleepMask[row.unix - start]
        } : []
        let grouped = Dictionary(grouping: sleepRows) { ($0.unix - start) / 60 }
        var windows: [Window] = []
        if validNight && session.isComplete {
            for s in stride(from: start, to: end, by: 60) where s + 60 <= end {
                windows.append(window(grouped[(s - start) / 60] ?? [], start: s, end: s + 60))
            }
        }
        let rr = consensus(windows.compactMap(\.rpm), attempts: windows.count, minimum: 5, fraction: 0.5)
        var aligned: [FusionWindow] = []
        if validNight && session.isComplete {
            for burst in optical.acceptedBursts.sorted(by: { $0.endUnix < $1.endUnix }) {
                let exclusive = Int(burst.endUnix) + 1, s = exclusive - 40
                guard s >= start, exclusive <= end,
                      aligned.last.map({ $0.endUnixExclusive <= s }) ?? true else { continue }
                let firstBucket = (s - start) / 60
                let lastBucket = (exclusive - 1 - start) / 60
                let localRows = (firstBucket...lastBucket).flatMap { grouped[$0] ?? [] }
                let rrWindow = window(localRows, start: s, end: exclusive)
                let agrees = rrWindow.rpm.map { abs($0 - burst.breathsPerMinute) <= 2 } ?? false
                aligned.append(FusionWindow(endUnixExclusive: exclusive, opticalRPM: burst.breathsPerMinute,
                    rr: rrWindow, agreed: agrees, morphology: burst.morphology))
            }
        }
        let matched = aligned.compactMap { item -> Double? in
            guard item.agreed, let value = item.rr.rpm else { return nil }
            return (value + item.opticalRPM) / 2
        }
        let fusion = consensus(matched, attempts: aligned.count, minimum: 3, fraction: 2.0 / 3.0)
        return Report(hrv: hrv(hrvWindows, start: start, end: end, stageComplete: session.isComplete),
            respiratoryWindows: windows, agreeingRRWindows: rr.0, rrCandidateRPM: rr.1,
            opticalObservedSeconds: optical.observedSeconds.filter { start <= Int($0) && Int($0) < end }.count,
            opticalUsableSeconds: optical.usableSeconds.filter { start <= Int($0) && Int($0) < end }.count,
            opticalCoverageTruncated: optical.coverageTruncated,
            alignedOpticalWindows: aligned, agreeingOpticalWindows: fusion.0, fusedCandidateRPM: fusion.1,
            phase5Respiration: validNight && session.isComplete ? RespirationV4Evidence.evaluate(sleepRows, start: start, end: end, stages: session.staging.segments) : nil,
            phase5OxygenQuality: validNight && session.isComplete ? OxygenHighSignalEvidence.calculate(sleepRows) : nil)
    }
}

import Foundation

enum NightTemperature {
    static let source = "v18-offset65-candidate"
    static let quietEquilibriumMotionG = 0.015
    static let minimumOvernightSpanSeconds = 7200
    static let warmupSkipSpanSeconds = 3600
    static let warmupDurationSeconds = 900
    static let minimumCoverageFraction = 0.25
    static let minimumCoveredThirds = 2

    struct Measurement { let celsius: Double?; let seconds: Int }

    /// Diagnostic evidence for dual/triple-thermistor heat-flux research (`inner[61:63]` Ambient,
    /// `inner[63:65]` Cell, `inner[65:67]` Skin). Preserved strictly in shadow mode: held-out
    /// cross-night regression did not generalize to <= 0.15C without overfitting.
    struct ThermalFluxShadowReport: Codable, Equatable {
        let steadySkinMedianC: Double?
        let postWarmupStillTrimmedC: Double?
        let ambientAux1MedianC: Double?
        let cellAux2MedianC: Double?
        let skinMinusAmbientC: Double?
        let cellMinusAmbientC: Double?
        let auxSampleSeconds: Int
    }

    /// Mutually exclusive first-failure counts, over canonical in-session seconds.
    /// Enforces representative overnight coverage for >= 2h sleeps while preserving
    /// the 300-second floor for short validation fixtures (< 2h).
    struct Funnel: Codable, Equatable {
        var hasSession = false
        var inputRecords = 0
        var inSessionRecords = 0
        var uniqueSeconds = 0
        var rejectedWearing = 0
        var rejectedHR = 0
        var rejectedMissingMotion = 0
        var rejectedInvalidMotion = 0
        var rejectedActiveMotion = 0
        var rejectedMissingTemperature = 0
        var rejectedInvalidTemperature = 0
        var eligibleSeconds = 0
        var candidateCelsius: Double? = nil
        var minimumEligibleSeconds = 300
        var requiredEligibleSeconds = 300
        var coveredThirds = 0
        var postWarmupStillSeconds = 0
        var warmupSkippedSeconds = 0
        var aggregationStrategy = "representative-median"
        var thermalShadow: ThermalFluxShadowReport? = nil
    }

    /// A night-bound, motion-verified sensor candidate, not a clinical reading.
    static func measure(_ samples: [V18Sample], session: SleepSession?) -> Measurement {
        let result = funnel(samples, session: session)
        return Measurement(celsius: result.candidateCelsius, seconds: result.eligibleSeconds)
    }

    static func funnel(_ samples: [V18Sample], session: SleepSession?) -> Funnel {
        var result = Funnel()
        result.inputRecords = samples.count
        guard let session else { return result }
        result.hasSession = true
        let sessionSpan = max(0, session.endUnix - session.startUnix)
        let requiredSeconds: Int
        if sessionSpan >= minimumOvernightSpanSeconds {
            requiredSeconds = max(
                result.minimumEligibleSeconds,
                Int((Double(sessionSpan) * minimumCoverageFraction).rounded())
            )
        } else {
            requiredSeconds = result.minimumEligibleSeconds
        }
        result.requiredEligibleSeconds = requiredSeconds

        let inSession = samples.filter {
            session.startUnix <= $0.unix && $0.unix < session.endUnix
        }
        result.inSessionRecords = inSession.count
        let unique = HistoricalCaptureRecovery.merged(inSession)
        result.uniqueSeconds = unique.count

        var allEligible: [(unix: Int, temp: Double, motion: Double, aux1: Double?, aux2: Double?)] = []
        for row in unique.values.sorted(by: { $0.unix < $1.unix }) {
            guard row.wearing else { result.rejectedWearing += 1; continue }
            guard (35...220).contains(row.heartRate) else { result.rejectedHR += 1; continue }
            guard let motion = row.dynamicAccelG else { result.rejectedMissingMotion += 1; continue }
            guard motion.isFinite, motion >= 0 else { result.rejectedInvalidMotion += 1; continue }
            guard motion <= Hrv.restingQuietAccelG else { result.rejectedActiveMotion += 1; continue }
            guard let temp = row.skinTempC else { result.rejectedMissingTemperature += 1; continue }
            guard temp.isFinite, (20...43).contains(temp) else { result.rejectedInvalidTemperature += 1; continue }
            allEligible.append((unix: row.unix, temp: temp, motion: motion, aux1: row.tempAux1C, aux2: row.tempAux2C))
        }
        result.eligibleSeconds = allEligible.count

        guard !allEligible.isEmpty, allEligible.count >= requiredSeconds else {
            return result
        }

        // For >= 2h sleep sessions, verify samples span at least 2 distinct thirds
        // so concentrated onset/wake bursts cannot masquerade as overnight temperature.
        func countThirds(_ entries: [(unix: Int, temp: Double, motion: Double, aux1: Double?, aux2: Double?)]) -> Int {
            guard sessionSpan > 0 else { return 0 }
            var thirds = Set<Int>()
            for e in entries {
                let frac = Double(e.unix - session.startUnix) / Double(sessionSpan)
                thirds.insert(min(2, max(0, Int(floor(frac * 3.0)))))
            }
            return thirds.count
        }

        let thirdsAll = countThirds(allEligible)
        result.coveredThirds = thirdsAll
        if sessionSpan >= minimumOvernightSpanSeconds && thirdsAll < minimumCoveredThirds {
            return result
        }

        // Compute verified median across representative overnight eligible samples;
        // retain post-warmup stillness + 10% trimmed mean strictly in shadow mode
        // because held-out accuracy did not improve over representative median.
        var shadowSlice = allEligible
        if sessionSpan >= warmupSkipSpanSeconds {
            let warmupCutoff = session.startUnix + warmupDurationSeconds
            let postWarmup = allEligible.filter { $0.unix >= warmupCutoff }
            result.warmupSkippedSeconds = allEligible.count - postWarmup.count
            let postWarmupStill = postWarmup.filter { $0.motion <= quietEquilibriumMotionG }
            result.postWarmupStillSeconds = postWarmupStill.count

            let stillThirds = countThirds(postWarmupStill)
            let postWarmupThirds = countThirds(postWarmup)
            if postWarmupStill.count >= requiredSeconds && (sessionSpan < minimumOvernightSpanSeconds || stillThirds >= minimumCoveredThirds) {
                shadowSlice = postWarmupStill
            } else if postWarmup.count >= requiredSeconds && (sessionSpan < minimumOvernightSpanSeconds || postWarmupThirds >= minimumCoveredThirds) {
                shadowSlice = postWarmup
            } else {
                let allStill = allEligible.filter { $0.motion <= quietEquilibriumMotionG }
                if allStill.count >= requiredSeconds && (sessionSpan < minimumOvernightSpanSeconds || countThirds(allStill) >= minimumCoveredThirds) {
                    shadowSlice = allStill
                }
            }
        }

        let tempsAll = allEligible.map(\.temp)
        result.candidateCelsius = Stats.median(tempsAll)
        result.aggregationStrategy = "representative-median"

        let shadowSorted = shadowSlice.map(\.temp).sorted()
        let shadowTrimmedC: Double?
        if shadowSorted.count >= 20 {
            let trim = shadowSorted.count / 10
            shadowTrimmedC = Stats.mean(Array(shadowSorted[trim..<(shadowSorted.count - trim)]))
        } else {
            shadowTrimmedC = Stats.median(shadowSorted)
        }

        let aux1 = shadowSlice.compactMap(\.aux1).filter { $0.isFinite && (-20...80).contains($0) }
        let aux2 = shadowSlice.compactMap(\.aux2).filter { $0.isFinite && (-20...80).contains($0) }
        if !aux1.isEmpty || !aux2.isEmpty || shadowTrimmedC != nil {
            let steadySkin = result.candidateCelsius
            let a1Med = aux1.isEmpty ? nil : Stats.median(aux1)
            let a2Med = aux2.isEmpty ? nil : Stats.median(aux2)
            result.thermalShadow = ThermalFluxShadowReport(
                steadySkinMedianC: steadySkin,
                postWarmupStillTrimmedC: shadowTrimmedC,
                ambientAux1MedianC: a1Med,
                cellAux2MedianC: a2Med,
                skinMinusAmbientC: steadySkin.flatMap { s in a1Med.map { s - $0 } },
                cellMinusAmbientC: a2Med.flatMap { c in a1Med.map { c - $0 } },
                auxSampleSeconds: min(aux1.count, aux2.count)
            )
        }
        return result
    }
}

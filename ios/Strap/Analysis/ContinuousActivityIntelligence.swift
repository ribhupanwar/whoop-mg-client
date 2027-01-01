import Foundation

/// Continuous automatic workout detection & multi-sport classification consuming
/// verified R21 100 Hz primary + R22 Tag-6 25 Hz fallback + R18 firmware telemetry.
/// Preserves protected Sleep, HRV, Recovery, Strain, Calories, and ActivityDetect.
enum ContinuousActivityIntelligence {
    enum SportKind: String, Codable, Equatable, CaseIterable {
        case walking
        case running
        case cycling
        case indoorCycling = "indoor_cycling"
        case outdoorCycling = "outdoor_cycling"
        case elliptical
        case rowing
        case strengthTraining = "strength_training"
        case mixedHIIT = "mixed_hiit"
        case stationaryRest = "stationary_rest"
        case unknown

        var isCycling: Bool { self == .cycling || self == .indoorCycling || self == .outdoorCycling }
    }

    struct RankedCandidate: Codable, Equatable {
        let label: String
        let probability: Double
    }

    struct RawIMUSecondWindow: Equatable {
        let unix: Int
        let ax: [Double]
        let ay: [Double]
        let az: [Double]
        let gxDPS: [Double]?
        let gyDPS: [Double]?
        let gzDPS: [Double]?
        let accelRailSamples: Int
        let gyroRailSamples: Int
        var recordIndex: UInt32? = nil
        var subsecQ15: UInt16? = nil

        var hasFullGyro: Bool {
            gxDPS?.count == 25 && gyDPS?.count == 25 && gzDPS?.count == 25
        }
    }

    struct RawMotionInput {
        var ax: [Double] = [], ay: [Double] = [], az: [Double] = []
        var gx: [Double] = [], gy: [Double] = [], gz: [Double] = []
        var hasGyro = true
        var accelRails = 0, gyroRails = 0
    }

    // Build axes, availability and raw rail counts over the same records.
    // Keep the complete contiguous run independently for the HMM join and
    // strength veto. This preserves the existing rail denominator policy.
    static func assembleMotion(_ recs: [RawIMUSecondWindow], maxSeconds: Int? = nil) -> RawMotionInput {
        var input = RawMotionInput()
        let source = recs.suffix(maxSeconds ?? recs.count)
        for rec in source {
            input.accelRails += rec.accelRailSamples
            input.gyroRails += rec.gyroRailSamples
            input.ax.append(contentsOf: rec.ax)
            input.ay.append(contentsOf: rec.ay)
            input.az.append(contentsOf: rec.az)
            if input.hasGyro, rec.hasFullGyro, let gx = rec.gxDPS, let gy = rec.gyDPS, let gz = rec.gzDPS {
                input.gx.append(contentsOf: gx)
                input.gy.append(contentsOf: gy)
                input.gz.append(contentsOf: gz)
            } else {
                input.hasGyro = false
            }
        }
        return input
    }

    static func motionJoinIsContinuous(previousEnd: Int, previousHasGyro: Bool,
                                       currentHasGyro: Bool, records: [RawIMUSecondWindow]) -> Bool {
        guard let first = records.first, previousEnd >= first.unix,
              previousHasGyro == currentHasGyro else { return false }
        return !currentHasGyro || records.filter { $0.unix >= previousEnd }.allSatisfy(\.hasFullGyro)
    }

    // Return only a complete suffix ending at this decision. A short or
    // missing tail must never fall back to an older pre-gap observation.
    static func trailingMotion(
        _ slice: [V18Sample], raw: [Int: RawIMUSecondWindow]
    ) -> [RawIMUSecondWindow] {
        var run: [RawIMUSecondWindow] = []
        for sample in slice.reversed() {
            guard let rec = raw[sample.unix], rec.unix == sample.unix,
                  rec.ax.count == 25, rec.ay.count == 25, rec.az.count == 25,
                  rec.subsecQ15.map({ $0 < 32768 }) ?? true else { break }
            if let newer = run.last {
                guard newer.unix == rec.unix + 1, newer.subsecQ15 == rec.subsecQ15,
                      newer.recordIndex == rec.recordIndex.map({ $0 &+ 1 }) else { break }
            }
            run.append(rec)
        }
        guard run.count >= 4 else { return [] }
        return run.reversed()
    }

    struct ContinuousSession: Codable, Equatable, Identifiable {
        let startUnix: Int
        let endUnix: Int
        let sport: SportKind
        let confidence: Double
        let provenance: FirmwareMotionTelemetry.MotionSourceProvenance
        let meanHRBPM: Double?
        let meanDynAccelG: Double
        let pausedSeconds: Int
        let orientationChanges: Int
        let spectralConsistencyCPM: Double?
        var confirmedUnix: Int? = nil
        var detectionLatencyS: Int = 0
        var stepDelta: Int = 0
        var topCandidates: [RankedCandidate] = []
        var titanV2Sport: String? = nil
        var titanV2Confidence: Double? = nil
        var shadowGymOODAcceptedWindows: Int = 0
        var shadowGymOODRejectedWindows: Int = 0
        var shadowGymSetCount: Int = 0
        var shadowGymRepCount: Int = 0

        var id: Int { startUnix }
        var durationS: Int { max(0, endUnix - startUnix + 1) }

        init(
            startUnix: Int,
            endUnix: Int,
            sport: SportKind,
            confidence: Double,
            provenance: FirmwareMotionTelemetry.MotionSourceProvenance,
            meanHRBPM: Double?,
            meanDynAccelG: Double,
            pausedSeconds: Int,
            orientationChanges: Int,
            spectralConsistencyCPM: Double?,
            confirmedUnix: Int? = nil,
            detectionLatencyS: Int = 0,
            stepDelta: Int = 0,
            topCandidates: [RankedCandidate] = [],
            titanV2Sport: String? = nil,
            titanV2Confidence: Double? = nil,
            shadowGymOODAcceptedWindows: Int = 0,
            shadowGymOODRejectedWindows: Int = 0,
            shadowGymSetCount: Int = 0,
            shadowGymRepCount: Int = 0
        ) {
            self.startUnix = startUnix
            self.endUnix = endUnix
            self.sport = sport
            self.confidence = confidence
            self.provenance = provenance
            self.meanHRBPM = meanHRBPM
            self.meanDynAccelG = meanDynAccelG
            self.pausedSeconds = pausedSeconds
            self.orientationChanges = orientationChanges
            self.spectralConsistencyCPM = spectralConsistencyCPM
            self.confirmedUnix = confirmedUnix
            self.detectionLatencyS = detectionLatencyS
            self.stepDelta = stepDelta
            self.topCandidates = topCandidates
            self.titanV2Sport = titanV2Sport
            self.titanV2Confidence = titanV2Confidence
            self.shadowGymOODAcceptedWindows = shadowGymOODAcceptedWindows
            self.shadowGymOODRejectedWindows = shadowGymOODRejectedWindows
            self.shadowGymSetCount = shadowGymSetCount
            self.shadowGymRepCount = shadowGymRepCount
        }

        private enum CodingKeys: String, CodingKey {
            case startUnix, endUnix, sport, confidence, provenance, meanHRBPM
            case meanDynAccelG, pausedSeconds, orientationChanges, spectralConsistencyCPM
            case confirmedUnix, detectionLatencyS, stepDelta
            case topCandidates, titanV2Sport, titanV2Confidence
            case shadowGymOODAcceptedWindows, shadowGymOODRejectedWindows, shadowGymSetCount, shadowGymRepCount
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            startUnix = try c.decode(Int.self, forKey: .startUnix)
            endUnix = try c.decode(Int.self, forKey: .endUnix)
            sport = try c.decode(SportKind.self, forKey: .sport)
            confidence = try c.decode(Double.self, forKey: .confidence)
            provenance = try c.decode(FirmwareMotionTelemetry.MotionSourceProvenance.self, forKey: .provenance)
            meanHRBPM = try c.decodeIfPresent(Double.self, forKey: .meanHRBPM)
            meanDynAccelG = try c.decode(Double.self, forKey: .meanDynAccelG)
            pausedSeconds = try c.decode(Int.self, forKey: .pausedSeconds)
            orientationChanges = try c.decode(Int.self, forKey: .orientationChanges)
            spectralConsistencyCPM = try c.decodeIfPresent(Double.self, forKey: .spectralConsistencyCPM)
            confirmedUnix = try c.decodeIfPresent(Int.self, forKey: .confirmedUnix)
            detectionLatencyS = try c.decodeIfPresent(Int.self, forKey: .detectionLatencyS) ?? 0
            stepDelta = try c.decodeIfPresent(Int.self, forKey: .stepDelta) ?? 0
            topCandidates = try c.decodeIfPresent([RankedCandidate].self, forKey: .topCandidates) ?? []
            titanV2Sport = try c.decodeIfPresent(String.self, forKey: .titanV2Sport)
            titanV2Confidence = try c.decodeIfPresent(Double.self, forKey: .titanV2Confidence)
            shadowGymOODAcceptedWindows = try c.decodeIfPresent(Int.self, forKey: .shadowGymOODAcceptedWindows) ?? 0
            shadowGymOODRejectedWindows = try c.decodeIfPresent(Int.self, forKey: .shadowGymOODRejectedWindows) ?? 0
            shadowGymSetCount = try c.decodeIfPresent(Int.self, forKey: .shadowGymSetCount) ?? 0
            shadowGymRepCount = try c.decodeIfPresent(Int.self, forKey: .shadowGymRepCount) ?? 0
        }
    }

    private struct WindowEval {
        let startUnix: Int
        let endUnix: Int
        var sport: SportKind
        var confidence: Double
        let provenance: FirmwareMotionTelemetry.MotionSourceProvenance
        let meanHR: Double
        let meanAccel: Double
        let orientationChanges: Int
        let spectralCPM: Double?
        var topCandidates: [RankedCandidate] = []
        var titanV2Sport: String? = nil
        var titanV2Confidence: Double? = nil
        var shadowGymOODAcceptedWindows: Int = 0
        var shadowGymOODRejectedWindows: Int = 0
        var shadowGymSetCount: Int = 0
        var shadowGymRepCount: Int = 0
    }

    /// Sums positive step increments without bridging provenance switches or transient counter wraps.
    static func provenanceStepDelta(_ samples: [V18Sample]) -> Int {
        var totalSteps = 0
        var prevStep: Int? = nil
        var prevProv: V18StepSourceProvenance? = nil
        var prevUnix: Int? = nil
        for sample in samples {
            let prov = sample.stepSourceProvenance
            let cur = sample.stepCounter
            let su = Int(sample.unix)
            if let oldProv = prevProv, oldProv != prov {
                prevStep = cur
                prevProv = prov
                prevUnix = su
                continue
            }
            if let cur, cur >= 0 {
                if let prev = prevStep {
                    let dt = prevUnix.map { max(1, su - $0) } ?? 1
                    let maxInc = 6 * dt
                    if cur >= prev {
                        let delta = cur - prev
                        if delta <= maxInc { totalSteps += delta }
                    } else if cur <= maxInc {
                        totalSteps += cur
                    }
                }
                prevStep = cur
                prevUnix = su
            }
            prevProv = prov
        }
        return totalSteps
    }

    /// Computes step cadence (spm) without bridging inner[56]&0x10 provenance switches.
    static func provenanceIsolatedStepRateSPM(_ samples: [V18Sample]) -> Double {
        var totalSteps = 0
        var totalSecs = 0
        var prevStep: Int? = nil
        var prevProv: V18StepSourceProvenance? = nil
        for sample in samples {
            let prov = sample.stepSourceProvenance
            let cur = sample.stepCounter
            if let oldProv = prevProv, oldProv != prov {
                prevStep = cur
                prevProv = prov
                continue
            }
            if let cur, cur >= 0 {
                if let prev = prevStep {
                    totalSteps += cur >= prev ? (cur - prev) : cur
                    totalSecs += 1
                }
                prevStep = cur
            }
            prevProv = prov
        }
        return totalSecs > 0 ? (Double(totalSteps) / Double(totalSecs)) * 60.0 : 0.0
    }

    static func gravityPlaneSymmetry(
        windowV18: [V18Sample],
        r21Rows: [PhysiologicalFeatureProvider.V21SecondSummary] = []
    ) -> Double? {
        var gxVals: [Double] = []
        var gyVals: [Double] = []
        var gzVals: [Double] = []
        for r in r21Rows {
            if let gx = r.meanGravityXG, let gy = r.meanGravityYG, let gz = r.meanGravityZG,
               gx.isFinite, gy.isFinite, gz.isFinite {
                gxVals.append(gx)
                gyVals.append(gy)
                gzVals.append(gz)
            }
        }
        if gxVals.count < 10 {
            gxVals.removeAll(); gyVals.removeAll(); gzVals.removeAll()
            for s in windowV18 {
                if let gx = s.gravityXG, let gy = s.gravityYG, let gz = s.gravityZG,
                   gx.isFinite, gy.isFinite, gz.isFinite {
                    gxVals.append(gx)
                    gyVals.append(gy)
                    gzVals.append(gz)
                }
            }
        }
        guard gxVals.count >= 10 else { return nil }
        let varZ = Stats.variance(gzVals)
        let xyMags = zip(gxVals, gyVals).map { hypot($0, $1) }
        let varXY = Stats.variance(xyMags)
        guard varZ + varXY >= 0.004, varZ > 0.0, varXY > 0.0 else { return nil }
        return 1.0 - abs(varZ - varXY) / max(varZ, varXY)
    }

    static func ellipticalSignatureScore(
        dynamicAccel: [Double], orientationChanges: Int, spectralCPM: Double?, burstRatio: Double
    ) -> Double {
        ellipticalSignatureScoreR21(
            dynamicAccel: dynamicAccel, orientationChanges: orientationChanges,
            spectralCPM: spectralCPM, burstRatio: burstRatio
        )
    }

    static func ellipticalSignatureScoreR21(
        dynamicAccel: [Double], orientationChanges: Int, spectralCPM: Double?, burstRatio: Double,
        r21Rows: [PhysiologicalFeatureProvider.V21SecondSummary] = [],
        gravitySymmetry: Double? = nil
    ) -> Double {
        var score = spectralCPM.map { (60.0...180.0).contains($0) } == true ? 0.15 : 0.0
        if dynamicAccel.count >= 2 && orientationChanges <= 1 && Stats.variance(dynamicAccel) < 0.005 {
            score += 0.10
        }
        if burstRatio >= 0.08 { score -= 0.20 }
        if r21Rows.count >= 10 {
            let gyroVals = r21Rows.compactMap(\.qualifiedAngularVelocityRMSDPS)
            if gyroVals.count >= 5 {
                let gyroVar = Stats.variance(gyroVals)
                if gyroVar < 50.0, let cpm = spectralCPM, (60.0...180.0).contains(cpm) {
                    score += 0.10
                } else if gyroVar < 100.0 {
                    score += 0.05
                }
            }
        }
        if let sym = gravitySymmetry, sym >= 0.55, orientationChanges <= 2 {
            score += 0.12
        }
        return max(0.0, score)
    }

    static func rowingSignatureScore(
        r21Rows: [PhysiologicalFeatureProvider.V21SecondSummary],
        spectralCPM: Double?, zcX: Double, zcZ: Double, stepSPM: Double,
        gravitySymmetry: Double? = nil
    ) -> Double {
        var score = 0.0
        guard r21Rows.count >= 20 else {
            if let cpm = spectralCPM, (18.0...46.0).contains(cpm) { score += 0.15 }
            if zcX > zcZ { score += 0.10 }
            return max(0.0, score)
        }
        let qualified: [(unix: Int, accel: Double)] = r21Rows.compactMap { row in
            guard let accel = row.qualifiedCenteredAccelerationRMSG else { return nil }
            return (unix: row.unix, accel: accel)
        }
        guard qualified.count >= 20 else { return 0.0 }
        let accelSeries = qualified.map { $0.accel }
        guard accelSeries.min() != accelSeries.max() else { return 0.0 }
        let meanA = Stats.mean(accelSeries)
        let detrended = accelSeries.map { $0 - meanA }
        var zc = 0
        var previousSign = 0
        var previousUnix: Int?
        for (sample, value) in zip(qualified, detrended) {
            if let previousUnix, sample.unix != previousUnix + 1 { previousSign = 0 }
            previousUnix = sample.unix
            // Mean-only samples don't add a crossing, and gaps reset continuity.
            if value == 0 { continue }
            let sign = value > 0 ? 1 : -1
            if previousSign != 0 && previousSign != sign { zc += 1 }
            previousSign = sign
        }
        let durationS = max(1, (qualified.last?.unix ?? 0) - (qualified.first?.unix ?? 0) + 1)
        let strokeRateCPM = (Double(zc) / 2.0) * (60.0 / Double(durationS))
        if (18.0...40.0).contains(strokeRateCPM) { score += 0.30 }
        let maxD = detrended.max() ?? 0.0
        let minD = detrended.min() ?? 0.0
        let posPeaks = detrended.filter { $0 > 0.5 * maxD }
        let negPeaks = detrended.filter { $0 < 0.5 * minD }
        if !posPeaks.isEmpty && !negPeaks.isEmpty {
            let ratio = Stats.mean(posPeaks) / max(1e-6, abs(Stats.mean(negPeaks)))
            if (1.5...5.0).contains(ratio) { score += 0.20 }
        }
        if let sym = gravitySymmetry, sym >= 0.65, stepSPM >= 60.0 {
            score -= 0.20
        }
        return max(0.0, score)
    }

    private static func scoreWindow(
        _ windowV18: [V18Sample],
        imuByUnix: [Int: PhysiologicalFeatureProvider.V21SecondSummary],
        v22ByUnix: [Int: PhysiologicalFeatureProvider.V22SecondSummary],
        restingHR: Double
    ) -> WindowEval {
        guard !windowV18.isEmpty else {
            return WindowEval(startUnix: 0, endUnix: 0, sport: .unknown, confidence: 0,
                              provenance: .unavailable, meanHR: restingHR, meanAccel: 0,
                              orientationChanges: 0, spectralCPM: nil)
        }
        let s0 = windowV18.first!.unix
        let s1 = windowV18.last!.unix
        let wearingCount = windowV18.filter(\.wearing).count
        guard wearingCount >= max(1, windowV18.count / 2) else {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .unknown, confidence: 0,
                              provenance: .unavailable, meanHR: restingHR, meanAccel: 0,
                              orientationChanges: 0, spectralCPM: nil)
        }

        let r21Rows = windowV18.compactMap { imuByUnix[$0.unix] }.filter { $0.qualifiedCenteredAccelerationRMSG != nil }
        let tag6Rows = windowV18.compactMap { v22ByUnix[$0.unix] }
        let prov: FirmwareMotionTelemetry.MotionSourceProvenance
        let meanAccel: Double
        let meanGyro: Double
        if !r21Rows.isEmpty {
            prov = .r21Primary
            meanAccel = Stats.mean(r21Rows.map(\.centeredAccelerationRMSG))
            let gyros = r21Rows.compactMap(\.qualifiedAngularVelocityRMSDPS)
            meanGyro = gyros.isEmpty ? 0 : Stats.mean(gyros)
        } else if !tag6Rows.isEmpty {
            let jerks = tag6Rows.compactMap(\.tag6PeakJerkG)
            if !jerks.isEmpty {
                prov = .r22Tag6Fallback
                meanAccel = Stats.mean(jerks)
            } else {
                prov = .r22Tag6Fallback
                let c = tag6Rows.compactMap(\.accelCenteredRMSG)
                meanAccel = c.isEmpty ? 0 : Stats.mean(c)
            }
            meanGyro = 0
        } else {
            prov = .unavailable
            let acc = windowV18.compactMap(\.dynamicAccelG).filter(\.isFinite)
            meanAccel = acc.isEmpty ? 0 : Stats.mean(acc)
            meanGyro = 0
        }

        let hrs = windowV18.map(\.heartRate).filter { (35...220).contains($0) }.map(Double.init)
        let meanHR = hrs.isEmpty ? restingHR : Stats.mean(hrs)
        let hrLift = meanHR - restingHR

        let telemetry = FirmwareMotionTelemetry.analyze(windowV18)
        let flatFrac = telemetry.orientation.stationaryFlatFraction ?? 0.0
        let orientChanges = telemetry.orientation.orientationChange5sCount
        let stepSPM = provenanceIsolatedStepRateSPM(windowV18)
        let walkFrac = Double(telemetry.steps.walkGaitSeconds) / Double(windowV18.count)
        let runFrac = Double(telemetry.steps.runGaitSeconds) / Double(windowV18.count)

        let dynVals = windowV18.compactMap(\.dynamicAccelG).filter(\.isFinite).sorted()
        let p90Dyn = dynVals.isEmpty ? 0 : dynVals[min(dynVals.count - 1, Int(0.90 * Double(dynVals.count)))]
        let burstRatio = dynVals.isEmpty ? 0 : p90Dyn - Stats.median(dynVals)

        let spectralCPM = telemetry.optical.medianSpectralPeakCPM
        let satFrac = Double(telemetry.optical.saturatedSeconds) / Double(windowV18.count)
        if satFrac > 0.70 && meanAccel < 0.08 {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .unknown, confidence: 0.25,
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }
        if (meanAccel < 0.03 && stepSPM < 12.0)
            || (flatFrac >= 0.70 && meanAccel < 0.05 && stepSPM < 12.0 && hrLift < 20.0)
            || (meanAccel < 0.05 && stepSPM < 20.0 && meanGyro < 18.0 && (hrLift < 26.0 || meanHR < 95.0))
            || (stepSPM < 12.0 && orientChanges == 0 && hrLift < 14.0 && meanAccel < 0.09) {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .stationaryRest, confidence: 0.90,
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }

        // Unknown rejection for physically inconsistent sensor combinations
        var sigConflicts = 0
        if runFrac >= 0.2 && walkFrac >= 0.2 { sigConflicts += 1 }
        if stepSPM >= 80.0 && meanAccel < 0.05 { sigConflicts += 1 }
        if meanGyro >= 30.0 && meanAccel < 0.03 { sigConflicts += 1 }
        if burstRatio >= 0.15 && stepSPM < 15.0 && meanGyro < 10.0 { sigConflicts += 1 }
        if let cpm = spectralCPM {
            if cpm < 30.0 && stepSPM >= 100.0 { sigConflicts += 1 }
            if cpm > 120.0 && meanGyro < 15.0 && stepSPM < 20.0 { sigConflicts += 1 }
        }
        if sigConflicts >= 2 && hrLift < 15.0 {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .unknown, confidence: 0.25,
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }

        // Reject low-information windows (insufficient sensor diversity)
        let hasIMU = prov != .unavailable
        if !hasIMU && hrLift < 20.0 && stepSPM < 30.0 && meanAccel < 0.08 {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .unknown, confidence: 0.20,
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }

        let gravitySymmetry = gravityPlaneSymmetry(windowV18: windowV18, r21Rows: r21Rows)

        var scores: [SportKind: Double] = Dictionary(uniqueKeysWithValues: SportKind.allCases.map { ($0, 0.0) })
        if (65.0...136.0).contains(stepSPM) && (hrLift >= 12.0 || walkFrac >= 0.35) { scores[.walking, default: 0] += 0.48 }
        if walkFrac >= 0.35 && hrLift >= 10.0 { scores[.walking, default: 0] += 0.38 }
        if (0.05...0.23).contains(meanAccel) && runFrac < 0.15 && stepSPM >= 50.0 { scores[.walking, default: 0] += 0.20 }

        if runFrac >= 0.25 { scores[.running, default: 0] += 0.45 }
        if stepSPM >= 142.0 { scores[.running, default: 0] += 0.42 }
        if meanAccel >= 0.26 && stepSPM >= 120.0 { scores[.running, default: 0] += 0.24 }

        var bikeScore = 0.0
        if hrLift >= 20.0 && stepSPM < 18.0 && burstRatio < 0.08 { bikeScore += 0.40 }
        if (0.04...0.15).contains(meanAccel) && burstRatio < 0.08 && orientChanges <= 1 && stepSPM < 25.0 && walkFrac < 0.30 { bikeScore += 0.34 }
        if ((10.0...42.0).contains(meanGyro) && stepSPM < 25.0 && walkFrac < 0.30) || (spectralCPM.map { (60.0...115.0).contains($0) && stepSPM < 18.0 && burstRatio < 0.08 } ?? false) {
            bikeScore += 0.26
        }
        if r21Rows.count >= 10 {
            let gyroVals = r21Rows.compactMap(\.qualifiedAngularVelocityRMSDPS)
            if gyroVals.count >= 5 && Stats.variance(gyroVals) < 50.0 && (10.0...42.0).contains(meanGyro) && stepSPM < 20.0 && burstRatio < 0.08 {
                bikeScore += 0.10
            }
        }
        if let sym = gravitySymmetry {
            if sym < 0.45 && orientChanges <= 1 && stepSPM < 25.0 {
                bikeScore += 0.12
            } else if sym >= 0.65 && (28.0...95.0).contains(meanGyro) {
                bikeScore = max(0.0, bikeScore - 0.12)
            }
        }
        let isOutdoorBike = orientChanges >= 1 || burstRatio >= 0.025 || meanGyro >= 28.0
        scores[isOutdoorBike ? .outdoorCycling : .indoorCycling, default: 0] = bikeScore

        // Elliptical: smooth bilateral swing without high impact jerk, elevated gyro (or accel+cadence smoothness when gyro absent)
        // Use only observed spectral and scalar motion evidence.
        var ellipticalBase = 0.0
        if (28.0...95.0).contains(meanGyro) && (0.09...0.26).contains(meanAccel) && burstRatio < 0.10 {
            ellipticalBase += 0.44
        } else if meanGyro == 0.0 && (0.09...0.26).contains(meanAccel) && burstRatio < 0.10 && (85.0...145.0).contains(stepSPM) && walkFrac < 0.40 && runFrac < 0.10 {
            ellipticalBase += 0.24
        }
        if (85.0...145.0).contains(stepSPM) && runFrac < 0.10 && walkFrac < 0.40 {
            ellipticalBase += 0.36
        }
        if let cpm = spectralCPM, (95.0...150.0).contains(cpm) && runFrac < 0.10 {
            ellipticalBase += 0.18
        }

        scores[.elliptical, default: 0] += ellipticalBase + ellipticalSignatureScoreR21(
            dynamicAccel: dynVals, orientationChanges: orientChanges, spectralCPM: spectralCPM, burstRatio: burstRatio,
            r21Rows: r21Rows, gravitySymmetry: gravitySymmetry
        )

        let zcRows = tag6Rows.compactMap(\.tag6AxisZeroCrossings).filter { $0.count == 3 }
        let zcX = zcRows.isEmpty ? 0.0 : Stats.mean(zcRows.map { Double($0[0]) })
        let zcZ = zcRows.isEmpty ? 0.0 : Stats.mean(zcRows.map { Double($0[2]) })
        var rowingBase = 0.0
        if stepSPM < 12.0 && meanGyro >= 42.0 && (0.09...0.32).contains(meanAccel) && burstRatio < 0.08 {
            rowingBase += 0.48
        } else if meanGyro == 0.0 && stepSPM < 12.0 && (0.09...0.32).contains(meanAccel) && burstRatio < 0.08 && orientChanges <= 2 && (zcX > zcZ || (spectralCPM.map { (18.0...46.0).contains($0) } ?? false)) {
            rowingBase += 0.36
        }
        if orientChanges <= 2 && burstRatio < 0.08 && (zcX > zcZ || (spectralCPM.map { (18.0...46.0).contains($0) } ?? false)) {
            rowingBase += 0.38
        }
        if hrLift >= 18.0 && stepSPM < 12.0 && burstRatio < 0.08 {
            rowingBase += 0.16
        }

        let rowingSig = rowingSignatureScore(
            r21Rows: r21Rows, spectralCPM: spectralCPM, zcX: zcX, zcZ: zcZ, stepSPM: stepSPM,
            gravitySymmetry: gravitySymmetry
        )

        scores[.rowing, default: 0] += rowingBase + rowingSig

        let nonSmooth = orientChanges >= 1 || burstRatio >= 0.06
        var strengthBase = 0.0
        if (stepSPM < 42.0 && (
            (meanAccel >= 0.11 && (hrLift >= 12.0 || orientChanges >= 2 || burstRatio >= 0.08))
            || (meanAccel >= 0.085 && hrLift >= 14.0 && (nonSmooth || p90Dyn >= 0.085))
            || (meanGyro >= 18.0 && (hrLift >= 14.0 || meanAccel >= 0.145) && (orientChanges >= 2 || burstRatio >= 0.08))
        )) || (stepSPM < 68.0 && walkFrac < 0.45 && meanAccel >= 0.14 && nonSmooth && hrLift >= 10.0) {
            strengthBase += 0.56
        }
        if meanGyro >= 18.0 && stepSPM < 35.0 && walkFrac < 0.25 && (hrLift >= 14.0 || meanAccel >= 0.145) && (orientChanges >= 1 || burstRatio >= 0.08) { strengthBase += 0.28 }
        if p90Dyn >= 0.080 && hrLift >= 12.0 && stepSPM < 68.0 && walkFrac < 0.45 { strengthBase += 0.22 }
        if meanAccel >= 0.080 && hrLift >= 22.0 && stepSPM < 65.0 && walkFrac < 0.35 && nonSmooth { strengthBase += 0.24 }

        // Strength-specific IMU onset signatures (guarded against resting daily arm gestures)
        var strengthSig = 0.0
        if !r21Rows.isEmpty && (hrLift >= 12.0 || meanAccel >= 0.145) {
            // Crest factor: impulsive bursts have high peak/RMS ratio
            let accelSeries = r21Rows.map(\.centeredAccelerationRMSG).compactMap { $0 }
            if accelSeries.count >= 10 {
                let rms = sqrt(Stats.mean(accelSeries.map { $0 * $0 }))
                let peak = accelSeries.max() ?? 0
                let crest = peak / max(1e-6, rms)
                if crest >= 2.5 { strengthSig += 0.20 }
                // Sparse chaotic bursts: high kurtosis (heavy tails)
                let meanA = Stats.mean(accelSeries)
                let centered = accelSeries.map { $0 - meanA }
                let m4 = Stats.mean(centered.map { $0 * $0 * $0 * $0 })
                let m2 = Stats.mean(centered.map { $0 * $0 })
                let kurt = m4 / max(1e-12, m2 * m2) - 3.0
                if kurt >= 1.5 { strengthSig += 0.15 }
                // Gravity posture stability accompanying impulsive/leptokurtic bursts
                if (crest >= 2.5 || kurt >= 1.5 || burstRatio >= 0.06) && orientChanges <= 2 && meanAccel >= 0.08 { strengthSig += 0.10 }
            }
        }

        scores[.strengthTraining, default: 0] += strengthBase + strengthSig

        if hrLift >= 35.0 && meanHR >= 140.0 && meanAccel >= 0.18 && burstRatio >= 0.08 && orientChanges >= 2 && runFrac < 0.20 {
            scores[.mixedHIIT, default: 0] += 0.68
            if meanGyro >= 35.0 { scores[.mixedHIIT, default: 0] += 0.20 }
        }

        let ranked = scores.sorted { $0.value > $1.value }
        let top = ranked[0]
        let second = ranked[1]
        if top.value < 0.55 || (top.value - second.value) < 0.08 {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .unknown, confidence: min(0.49, top.value),
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }
        return WindowEval(startUnix: s0, endUnix: s1, sport: top.key, confidence: min(0.99, top.value),
                          provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                          orientationChanges: orientChanges, spectralCPM: spectralCPM)
    }

    private static func rollingBaselines(_ ordered: [V18Sample]) -> [Double?] {
        var out: [Double?] = []
        out.reserveCapacity(ordered.count)
        var lo = 0
        var hi = 0
        for (i, s) in ordered.enumerated() {
            while lo < i && ordered[lo].unix < s.unix - 900 { lo += 1 }
            while hi < i && ordered[hi].unix <= s.unix - 180 { hi += 1 }
            let hrs = ordered[lo..<hi].map(\.heartRate).filter { (35...220).contains($0) }.map(Double.init)
            out.append(hrs.count >= 30 ? Stats.median(hrs) : nil)
        }
        return out
    }

    private static let titanToSport: [String: SportKind] = [
        "rest": .stationaryRest,
        "walking": .walking,
        "running": .running,
        "cycling": .cycling,
        "elliptical": .elliptical,
        "rowing": .rowing,
        "stair_climbing": .walking,
    ]

    static func evaluateShadowGymOOD(
        spanSamples: [V18Sample],
        rawIMUByUnix: [Int: RawIMUSecondWindow],
        oodModel: GymExerciseIntelligence.SubspaceOODModel? = nil,
        autoDetectionMode: GymExerciseIntelligence.AutoDetectionMode = .on,
        allowedExercises: Set<GymExerciseIntelligence.ExerciseKind>? = nil
    ) -> (acceptedWindows: Int, rejectedWindows: Int, setCount: Int, repCount: Int) {
        guard !rawIMUByUnix.isEmpty, spanSamples.count >= 4 else { return (0, 0, 0, 0) }
        var totalAcc = 0
        var totalRej = 0
        var totalSets = 0
        var totalReps = 0

        func flushChunk(_ recs: [RawIMUSecondWindow]) {
            guard recs.count >= 4 else { return }
            var axL: [Double] = [], ayL: [Double] = [], azL: [Double] = []
            var gxL: [Double] = [], gyL: [Double] = [], gzL: [Double] = []
            var hasG = true
            for rec in recs {
                let na = rec.ax.count
                let stride = max(1, Int((Double(na) / 25.0).rounded()))
                var j = 0
                while j <= na - stride {
                    let sInv = 1.0 / Double(stride)
                    var sx = 0.0, sy = 0.0, sz = 0.0
                    for k in 0..<stride { sx += rec.ax[j + k]; sy += rec.ay[j + k]; sz += rec.az[j + k] }
                    axL.append(sx * sInv); ayL.append(sy * sInv); azL.append(sz * sInv)
                    j += stride
                }
                if hasG, let rx = rec.gxDPS, let ry = rec.gyDPS, let rz = rec.gzDPS,
                   rx.count == na, ry.count == na, rz.count == na,
                   [rx, ry, rz].allSatisfy({ $0.allSatisfy { $0.isFinite } }) {
                    var jg = 0
                    while jg <= na - stride {
                        let sInv = 1.0 / Double(stride)
                        var sx = 0.0, sy = 0.0, sz = 0.0
                        for k in 0..<stride { sx += rx[jg + k]; sy += ry[jg + k]; sz += rz[jg + k] }
                        gxL.append(sx * sInv); gyL.append(sy * sInv); gzL.append(sz * sInv)
                        jg += stride
                    }
                } else {
                    hasG = false
                }
            }
            let winN = 100
            let nSamp = axL.count
            var acceptedRanges: [(Int, Int)] = []
            var s0 = 0
            while s0 + winN <= nSamp {
                let s1 = s0 + winN
                let dec = GymExerciseIntelligence.scoreSubspaceOODGate(
                    ax: Array(axL[s0..<s1]), ay: Array(ayL[s0..<s1]), az: Array(azL[s0..<s1]),
                    gxDPS: hasG ? Array(gxL[s0..<s1]) : nil,
                    gyDPS: hasG ? Array(gyL[s0..<s1]) : nil,
                    gzDPS: hasG ? Array(gzL[s0..<s1]) : nil,
                    model: oodModel,
                    sampleRateHz: 25.0
                )
                if dec.accepted {
                    totalAcc += 1
                    if let last = acceptedRanges.last, last.1 == s0 {
                        acceptedRanges[acceptedRanges.count - 1] = (last.0, s1)
                    } else {
                        acceptedRanges.append((s0, s1))
                    }
                } else {
                    totalRej += 1
                }
                s0 += winN
            }
            for (a0, a1) in acceptedRanges {
                let p0 = max(0, a0 - 25)
                let p1 = min(nSamp, a1 + 25)
                let gs = GymExerciseIntelligence.analyzeSession(
                    ax: Array(axL[p0..<p1]), ay: Array(ayL[p0..<p1]), az: Array(azL[p0..<p1]),
                    gxDPS: hasG ? Array(gxL[p0..<p1]) : nil,
                    gyDPS: hasG ? Array(gyL[p0..<p1]) : nil,
                    gzDPS: hasG ? Array(gzL[p0..<p1]) : nil,
                    sampleRateHz: 25.0,
                    autoDetectionMode: autoDetectionMode,
                    allowedExercises: allowedExercises
                )
                totalSets += gs.sets.count
                totalReps += gs.totalReps
            }
        }

        var run: [RawIMUSecondWindow] = []
        for s in spanSamples {
            let su = Int(s.unix)
            guard let rec = rawIMUByUnix[su], rec.unix == su,
                  (rec.ax.count == 25 || rec.ax.count == 100),
                  rec.ay.count == rec.ax.count, rec.az.count == rec.ax.count,
                  [rec.ax, rec.ay, rec.az].allSatisfy({ $0.allSatisfy { $0.isFinite } }) else {
                flushChunk(run); run.removeAll(keepingCapacity: true); continue
            }
            if let last = run.last, rec.unix != last.unix + 1 {
                flushChunk(run); run.removeAll(keepingCapacity: true)
            }
            run.append(rec)
        }
        flushChunk(run)
        return (totalAcc, totalRej, totalSets, totalReps)
    }

    static func detect(
        samples: [V18Sample],
        imuByUnix: [Int: PhysiologicalFeatureProvider.V21SecondSummary] = [:],
        v22ByUnix: [Int: PhysiologicalFeatureProvider.V22SecondSummary] = [:],
        restingHR: Double = 62.0,
        minimumDurationS: Int = 120,
        maxPauseS: Int = 90,
        rawIMUByUnix: [Int: RawIMUSecondWindow] = [:],
        enableTitanV2: Bool = true,
        reconnectUnix: Set<Int> = [],
        enableV9GymShadow: Bool = true,
        shadowGymOODModel: GymExerciseIntelligence.SubspaceOODModel? = nil
    ) -> [ContinuousSession] {
        var dedup: [Int: V18Sample] = [:]
        for s in samples {
            if let prev = dedup[s.unix], prev.header.recordIndex > s.header.recordIndex { continue }
            dedup[s.unix] = s
        }
        let ordered = dedup.keys.sorted().compactMap { dedup[$0] }
        guard ordered.count >= minimumDurationS else { return [] }

        var posMap: [Int: Int] = [:]
        for (i, s) in ordered.enumerated() { posMap[s.unix] = i }

        let v2Bundle = (enableTitanV2 && !rawIMUByUnix.isEmpty) ? TitanV2DefaultBundles.decoded : nil
        let hmmFilter = v2Bundle != nil ? TitanCausalHMMFilter(states: titanToSport.keys.sorted(), stayProb: 0.88) : nil

        var lastMotion: (end: Int, hasGyro: Bool)?
        func discontinuity(_ left: V18Sample, _ right: V18Sample) -> Bool {
            // Pause grace only applies to observed rest.
            right.unix != left.unix + 1 || reconnectUnix.contains(right.unix)
                || right.header.recordIndex != (left.header.recordIndex &+ 1)
        }

        let confirmS = min(75, minimumDurationS)
        var windows: [(eval: WindowEval, baseHR: Double, segID: Int, segFloorIdx: Int)] = []
        var idx = 0
        var loB = 0
        var hiB = 0
        var latchedBase: Double? = nil
        var lastEvU: Int? = nil
        var segFloorIdx = 0
        var segID = 0
        while idx < ordered.count {
            let startU = ordered[idx].unix
            while loB < idx && ordered[loB].unix < startU - 900 { loB += 1 }
            while hiB < idx && ordered[hiB].unix <= startU - 180 { hiB += 1 }
            var slice: [V18Sample] = []
            slice.reserveCapacity(30)
            let endCand = min(ordered.count, idx + 30)
            for s in ordered[idx..<endCand] {
                if s.unix - startU >= 30 { break }
                if let prevS = slice.last, discontinuity(prevS, s) { break }
                slice.append(s)
            }
            let previousMotion = lastMotion
            lastMotion = nil
            if slice.count >= 20 {
                let hrsB = ordered[loB..<hiB].map(\.heartRate).filter { (35...220).contains($0) }.map(Double.init)
                let rb: Double? = hrsB.count >= 30 ? Stats.median(hrsB) : nil
                let effBase = rb.map { max(restingHR, min(86.0, $0)) } ?? restingHR
                if let lu = lastEvU, startU - lu > 120 { latchedBase = nil }
                let useBase = latchedBase ?? effBase
                var ev = scoreWindow(slice, imuByUnix: imuByUnix, v22ByUnix: v22ByUnix, restingHR: useBase)

                if let bundle = v2Bundle, let hmm = hmmFilter, (ev.sport != .stationaryRest || ev.meanAccel >= 0.045) {
                    let recs = trailingMotion(slice, raw: rawIMUByUnix)
                    if !recs.isEmpty {
                        let full = assembleMotion(recs)
                        let cardio = assembleMotion(recs, maxSeconds: 5)
                        if !cardio.ax.isEmpty {
                            let axSub = cardio.ax, aySub = cardio.ay, azSub = cardio.az
                            let hasG = cardio.hasGyro
                            let gxSub = hasG ? cardio.gx : nil
                            let gySub = hasG ? cardio.gy : nil
                            let gzSub = hasG ? cardio.gz : nil
                            let q = TitanActivityIntelligence.assessR21WindowQualityV2(
                                ax: axSub, ay: aySub, az: azSub, gxDPS: gxSub, gyDPS: gySub, gzDPS: gzSub,
                                accelRailSamples: cardio.accelRails, gyroRailSamples: cardio.gyroRails
                            )
                            let model = hasG ? bundle.cardio6Axis : bundle.cardioAccel
                            let stepSPM = provenanceIsolatedStepRateSPM(slice)
                            let hrLift = ev.meanHR - useBase
                            if q.ok, let mod = model {
                                let fv = TitanActivityIntelligence.extractCardioFeaturesV2(
                                    ax: axSub, ay: aySub, az: azSub, gxDPS: gxSub, gyDPS: gySub, gzDPS: gzSub,
                                    sampleRateHz: 25.0, orientationMode: .mountInvariant
                                )
                                let pred = TitanActivityIntelligence.scoreForestV2(sample: fv, model: mod)
                                var probMap: [String: Double] = pred.allProbabilities
                                if probMap.isEmpty {
                                    for c in pred.topCandidates { probMap[c.label] = max(0.01, c.probability) }
                                }
                                // Require overlap at the last observation itself,
                                // including the sequence check across the join.
                                let continuous = previousMotion.map { previous in
                                    motionJoinIsContinuous(previousEnd: previous.end, previousHasGyro: previous.hasGyro,
                                                           currentHasGyro: hasG, records: recs)
                                } ?? false
                                if !continuous || pred.rejectedReason == "ood_z_radius" { hmm.reset() }
                                if pred.rejectedReason != "ood_z_radius" {
                                    lastMotion = (ev.endUnix, hasG)
                                }
                                let sm = hmm.step(probMap)
                                let ranked = sm.sorted { $0.value > $1.value }
                                ev.topCandidates = ranked.prefix(3).map { RankedCandidate(label: $0.key, probability: ($0.value * 10000).rounded() / 10000) }
                                let cycProb = sm["cycling"] ?? 0.0
                                if let topPair = ranked.first {
                                    let marS = topPair.value - (ranked.count > 1 ? ranked[1].value : 0.0)
                                    let limS = mod.limits[topPair.key]
                                    let limOK = limS.map { topPair.value >= $0.minProb && marS >= $0.minMargin && pred.zRms <= $0.maxZRms } ?? true
                                    if pred.rejectedReason != "ood_z_radius" && limOK {
                                        ev.titanV2Sport = topPair.key
                                        ev.titanV2Confidence = (topPair.value * 10000).rounded() / 10000
                                        if topPair.key == "rest" && hrLift >= 22.0 && stepSPM < 25.0 && cycProb >= 0.22 {
                                            ev.sport = stepSPM < 15.0 ? .indoorCycling : .cycling
                                            ev.confidence = max(ev.confidence, 0.68, cycProb)
                                        } else if topPair.key == "rest" && hrLift < 20.0 {
                                            ev.sport = .stationaryRest
                                            ev.confidence = max(ev.confidence, topPair.value)
                                        } else if let mapped = titanToSport[topPair.key], mapped != .stationaryRest {
                                            if mapped == .cycling && ev.sport.isCycling {
                                                ev.confidence = max(ev.confidence, topPair.value)
                                            } else if ev.sport == .strengthTraining || ev.sport == .unknown || topPair.value >= 0.72 {
                                                ev.sport = mapped
                                                ev.confidence = max(ev.confidence, topPair.value)
                                            }
                                        }
                                    } else if hrLift >= 22.0 && stepSPM < 25.0 && cycProb >= 0.24 && pred.rejectedReason != "ood_z_radius" {
                                        ev.sport = .indoorCycling
                                        ev.confidence = max(ev.confidence, 0.66, cycProb)
                                    }
                                }
                            }
                            if q.ok && ev.sport == .strengthTraining && (ev.titanV2Sport == nil || ev.titanV2Sport == "rest") {
                                // Preserve the strength veto's prior
                                // conservative gate on the longer run.
                                let sub = axSub.count
                                let fullQuality = TitanActivityIntelligence.assessR21WindowQualityV2(
                                    ax: Array(full.ax.suffix(sub)), ay: Array(full.ay.suffix(sub)),
                                    az: Array(full.az.suffix(sub)),
                                    gxDPS: full.hasGyro ? Array(full.gx.suffix(sub)) : nil,
                                    gyDPS: full.hasGyro ? Array(full.gy.suffix(sub)) : nil,
                                    gzDPS: full.hasGyro ? Array(full.gz.suffix(sub)) : nil,
                                    accelRailSamples: full.accelRails, gyroRailSamples: full.gyroRails
                                )
                                if fullQuality.ok {
                                    let repRes = TitanActivityIntelligence.countRepsPhysicsV2(
                                        ax: full.ax, ay: full.ay, az: full.az,
                                        gxDPS: full.hasGyro ? full.gx : nil,
                                        gyDPS: full.hasGyro ? full.gy : nil,
                                        gzDPS: full.hasGyro ? full.gz : nil,
                                        hz: 25.0
                                    )
                                    if !repRes.isPeriodicSet && (ev.meanHR - useBase) < 24.0 {
                                        ev.sport = .unknown
                                        ev.confidence = min(0.45, ev.confidence)
                                    }
                                }
                            }
                        }
                    }
                }

                if ev.sport != .stationaryRest && ev.sport != .unknown {
                    if latchedBase == nil { latchedBase = effBase }
                    lastEvU = slice.last?.unix
                }
                windows.append((ev, useBase, segID, segFloorIdx))
            }
            var nextIdx = min(ordered.count, idx + 15)
            var scan = idx + 1
            while scan <= nextIdx && scan < ordered.count {
                if discontinuity(ordered[scan - 1], ordered[scan]) {
                    hmmFilter?.reset()
                    segFloorIdx = scan
                    segID += 1
                    loB = scan
                    hiB = scan
                    latchedBase = nil
                    lastEvU = nil
                    nextIdx = scan
                    break
                }
                scan += 1
            }
            idx = nextIdx
        }

        var sessions: [ContinuousSession] = []
        var active: [(eval: WindowEval, baseHR: Double, segID: Int, segFloorIdx: Int)] = []
        var paused: [(eval: WindowEval, baseHR: Double, segID: Int, segFloorIdx: Int)] = []
        var pendingShift: [(eval: WindowEval, baseHR: Double, segID: Int, segFloorIdx: Int)] = []
        var onsetBuf: [(eval: WindowEval, baseHR: Double, segID: Int, segFloorIdx: Int)] = []
        var bridgedPauseSeconds = 0
        var causalConfirmU: Int? = nil
        var lastEmittedEnd: Int? = nil

        func lowerBoundUnix(_ unixTarget: Int) -> Int {
            var lo = 0
            var hi = ordered.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if ordered[mid].unix <= unixTarget {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            return lo
        }

        func refineBoundaries(rawStart: Int, rawEnd: Int, baseHR: Double, minSegIdx: Int) -> (Int, Int)? {
            var minI = minSegIdx
            if let lastEnd = lastEmittedEnd {
                minI = max(minI, lowerBoundUnix(lastEnd))
            }
            let iEndInit = posMap[rawEnd] ?? max(0, ordered.count - 1)
            guard minI < ordered.count, minI <= iEndInit else { return nil }
            var iStart = max(minI, posMap[rawStart] ?? minI)
            guard iStart <= iEndInit else { return nil }
            var iEnd = iEndInit

            // Preserve qualified R21 boundary evidence from main.
            let hasR21Start = imuByUnix[rawStart] != nil
            let hasR21End = imuByUnix[rawEnd] != nil
            func isActiveSec(_ i: Int) -> Bool {
                let s = ordered[i]
                let dyn = (s.dynamicAccelG.flatMap { $0.isFinite ? $0 : nil }) ?? 0.0
                let hrOK = (35...220).contains(s.heartRate) && (Double(s.heartRate) - baseHR) >= 14.0
                let gaitOK = s.activityClass == 1 || s.activityClass == 2
                // IMU-enhanced: check R21 if available at this second
                var imuOK = false
                if let imu = imuByUnix[s.unix] {
                    imuOK = imu.qualifiedCenteredAccelerationRMSG.map { $0 >= 0.05 } ?? false
                        || imu.qualifiedAngularVelocityRMSDPS.map { $0 >= 20.0 } ?? false
                }
                return dyn >= 0.060 || gaitOK || (hrOK && dyn >= 0.030) || imuOK
            }
            while iStart <= iEnd && !isActiveSec(iStart) { iStart += 1 }
            guard iStart <= iEnd else { return nil }
            while iEnd > iStart && !isActiveSec(iEnd) { iEnd -= 1 }
            var gap = 0
            var cursor = iStart - 1
            let anchorS = iStart
            while cursor >= minI && (ordered[anchorS].unix - ordered[cursor].unix) <= 45 {
                // Missing seconds are not evidence that the active bout continued.
                gap += ordered[cursor + 1].unix - ordered[cursor].unix - 1
                if gap > 8 { break }
                if isActiveSec(cursor) { iStart = cursor; gap = 0 }
                else { gap += 1; if gap > 8 { break } }
                cursor -= 1
            }

            // Secondary pass: use IMU to detect precise movement onset/offset within ±5s
            if hasR21Start && iStart > minI {
                for lookback in 1...min(5, iStart - minI) {
                    let unix = ordered[iStart - lookback].unix
                    if ordered[iStart].unix - unix > 5 || ordered[iStart - lookback + 1].unix - unix - 1 > maxPauseS { break }
                    if let imu = imuByUnix[unix] {
                        let accelOK = imu.qualifiedCenteredAccelerationRMSG.map { $0 >= 0.08 } ?? false
                        let gyroOK = imu.qualifiedAngularVelocityRMSDPS.map { $0 >= 30.0 } ?? false
                        if accelOK || gyroOK { iStart -= lookback; break }
                    }
                }
            }

            if hasR21End && iEnd < ordered.count - 1 {
                for lookahead in 1...min(5, ordered.count - 1 - iEnd) {
                    let unix = ordered[iEnd + lookahead].unix
                    if unix - ordered[iEnd].unix > 5 || discontinuity(ordered[iEnd + lookahead - 1], ordered[iEnd + lookahead]) { break }
                    if let imu = imuByUnix[unix] {
                        let accelQuiet = imu.qualifiedCenteredAccelerationRMSG.map { $0 < 0.03 } ?? false
                        let gyroQuiet = imu.qualifiedAngularVelocityRMSDPS.map { $0 < 10.0 } ?? false
                        if accelQuiet && gyroQuiet {
                            iEnd += lookahead
                        }
                        break // Stop at the first observed IMU row, as in Python.
                    }
                }
            }

            return (ordered[iStart].unix, ordered[iEnd].unix)
        }

        func flush() {
            defer { active.removeAll(); paused.removeAll(); pendingShift.removeAll(); bridgedPauseSeconds = 0; causalConfirmU = nil }
            guard let first = active.first, let last = active.last,
                  last.eval.endUnix - first.eval.startUnix + 1 >= minimumDurationS else { return }
            var counts: [SportKind: Int] = [:]
            var confSums: [SportKind: Double] = [:]
            var firstIdx: [SportKind: Int] = [:]
            var kindsCount = 0
            for (iW, item) in active.enumerated() {
                let k = item.eval.sport
                guard k != .stationaryRest && k != .unknown else { continue }
                counts[k, default: 0] += 1
                confSums[k, default: 0.0] += item.eval.confidence
                if firstIdx[k] == nil { firstIdx[k] = iW }
                kindsCount += 1
            }
            guard let dominant = counts.keys.max(by: { a, b in
                let ca = counts[a, default: 0], cb = counts[b, default: 0]
                if ca != cb { return ca < cb }
                let sa = (confSums[a, default: 0.0] * 1_000_000.0).rounded()
                let sb = (confSums[b, default: 0.0] * 1_000_000.0).rounded()
                if sa != sb { return sa < sb }
                let fa = firstIdx[a, default: Int.max], fb = firstIdx[b, default: Int.max]
                if fa != fb { return fa > fb }
                return a.rawValue < b.rawValue
            }) else { return }
            let provs = Set(active.map(\.eval.provenance))
            let prov: FirmwareMotionTelemetry.MotionSourceProvenance = provs.contains(.r21Primary) ? .r21Primary : (provs.contains(.r22Tag6Fallback) ? .r22Tag6Fallback : .unavailable)
            let cpms = active.compactMap(\.eval.spectralCPM)
            let baseUsed = Stats.mean(active.map(\.baseHR))
            guard let (refStart, refEnd) = refineBoundaries(rawStart: first.eval.startUnix, rawEnd: last.eval.endUnix, baseHR: baseUsed, minSegIdx: first.segFloorIdx) else { return }
            let refDur = refEnd - refStart + 1
            let meanHRVal = Stats.mean(active.map(\.eval.meanHR))
            let netActiveS = max(0, refDur - bridgedPauseSeconds)
            let loSpan = posMap[refStart] ?? 0
            let hiSpan = posMap[refEnd] ?? (ordered.count - 1)
            let spanSamples = loSpan <= hiSpan ? Array(ordered[loSpan...hiSpan]) : []
            let stepDeltaVal = provenanceStepDelta(spanSamples)
            let hasIMU = provs.contains { $0 != .unavailable }
            let activeFrac = Double(kindsCount) / Double(max(1, active.count))
            let minFrac = dominant == .strengthTraining ? 0.40 : 0.60
            let lowDriveBrief = (meanHRVal - baseUsed) < 28.0 && stepDeltaVal < 80 && netActiveS < 300
            let lowHRNonLocomotor = !hasIMU && meanHRVal < 96.5 && stepDeltaVal < 120
            let meanDynAcc = Stats.mean(active.map(\.eval.meanAccel))
            let meanConf = Stats.mean(active.map(\.eval.confidence))
            let lowStrainLowPower = !hasIMU && dominant == .strengthTraining && meanHRVal < 103.0 && meanDynAcc < 0.135
            let lowDynNonStep = !hasIMU && meanDynAcc < 0.115 && stepDeltaVal < 20 && meanHRVal < 118.0
            let lowHRLowConfBrief = !hasIMU && dominant == .strengthTraining && meanConf < 0.62 && stepDeltaVal < 20 && meanHRVal < 105.0
            let briefHousehold = !hasIMU && netActiveS < 270 && (meanHRVal - baseUsed) < 36.0
            let excessPauseNonIMU = !hasIMU && Double(bridgedPauseSeconds) > 0.30 * Double(max(1, refDur))
            let lowStrengthR21Daily = hasIMU && dominant == .strengthTraining && (meanHRVal - baseUsed) < 20.0 && meanDynAcc < 0.145 && meanHRVal < 96.0
            let confirmU = max(refStart, causalConfirmU ?? first.eval.endUnix)
            guard refDur >= minimumDurationS && activeFrac >= minFrac && !lowDriveBrief && !lowHRNonLocomotor && !lowStrainLowPower && !lowDynNonStep && !lowHRLowConfBrief && !briefHousehold && !excessPauseNonIMU && !lowStrengthR21Daily else { return }
            let spm = Double(stepDeltaVal) / max(1.0, Double(refDur) / 60.0)
            let finalSport: SportKind = (dominant == .strengthTraining && (meanHRVal - baseUsed) >= 35.0 && meanHRVal >= 140.0 && spm >= 30.0 && meanDynAcc >= 0.16) ? .mixedHIIT : dominant
            var aggCands: [String: [Double]] = [:]
            for row in active {
                for c in row.eval.topCandidates { aggCands[c.label, default: []].append(c.probability) }
            }
            let sessCands = aggCands
                .map { RankedCandidate(label: $0.key, probability: (Stats.mean($0.value) * 10000).rounded() / 10000) }
                .sorted { $0.probability > $1.probability }
                .prefix(3)
            let tSports = active.compactMap(\.eval.titanV2Sport)
            let tConfs = active.compactMap(\.eval.titanV2Confidence)
            let domTitan = Dictionary(grouping: tSports, by: { $0 }).max { $0.value.count < $1.value.count }?.key
            let shadowGym: (acceptedWindows: Int, rejectedWindows: Int, setCount: Int, repCount: Int)
            if enableV9GymShadow && !rawIMUByUnix.isEmpty && (finalSport == .strengthTraining || finalSport == .mixedHIIT || shadowGymOODModel != nil) {
                shadowGym = evaluateShadowGymOOD(spanSamples: spanSamples, rawIMUByUnix: rawIMUByUnix, oodModel: shadowGymOODModel)
            } else {
                shadowGym = (0, 0, 0, 0)
            }
            sessions.append(ContinuousSession(
                startUnix: refStart,
                endUnix: refEnd,
                sport: finalSport,
                confidence: Stats.mean(active.map(\.eval.confidence)),
                provenance: prov,
                meanHRBPM: meanHRVal,
                meanDynAccelG: Stats.mean(active.map(\.eval.meanAccel)),
                pausedSeconds: bridgedPauseSeconds,
                orientationChanges: active.reduce(0) { $0 + $1.eval.orientationChanges },
                spectralConsistencyCPM: cpms.isEmpty ? nil : Stats.median(cpms),
                confirmedUnix: confirmU,
                detectionLatencyS: max(0, confirmU - refStart),
                stepDelta: max(0, stepDeltaVal),
                topCandidates: Array(sessCands),
                titanV2Sport: domTitan,
                titanV2Confidence: tConfs.isEmpty ? nil : (Stats.mean(tConfs) * 10000).rounded() / 10000,
                shadowGymOODAcceptedWindows: shadowGym.acceptedWindows,
                shadowGymOODRejectedWindows: shadowGym.rejectedWindows,
                shadowGymSetCount: shadowGym.setCount,
                shadowGymRepCount: shadowGym.repCount
            ))
            lastEmittedEnd = refEnd
        }

        var onsetMiss = 0
        var prevSegID: Int? = nil
        for row in windows {
            if let prevSegID, row.segID != prevSegID {
                flush()
                onsetBuf.removeAll()
                onsetMiss = 0
            }
            prevSegID = row.segID
            let inactive = row.eval.sport == .stationaryRest || row.eval.sport == .unknown
            if active.isEmpty {
                if !inactive {
                    onsetMiss = 0
                    onsetBuf.append(row)
                    let activeCnt = onsetBuf.filter { $0.eval.sport != .stationaryRest && $0.eval.sport != .unknown }.count
                    if let f = onsetBuf.first, row.eval.endUnix - f.eval.startUnix + 1 >= confirmS && activeCnt >= 2 {
                        active = onsetBuf
                        causalConfirmU = row.eval.endUnix
                        onsetBuf.removeAll()
                        onsetMiss = 0
                    }
                } else if !onsetBuf.isEmpty && onsetMiss < 1 {
                    onsetMiss += 1
                    onsetBuf.append(row)
                } else {
                    onsetBuf.removeAll()
                    onsetMiss = 0
                }
                continue
            }
            if inactive {
                pendingShift.removeAll()
                paused.append(row)
                if let p0 = paused.first, row.eval.startUnix - p0.eval.startUnix + 15 > maxPauseS {
                    flush()
                }
                continue
            }
            if !paused.isEmpty {
                if let p0 = paused.first, let p1 = paused.last {
                    bridgedPauseSeconds += p1.eval.startUnix - p0.eval.startUnix + 15
                }
                active.append(contentsOf: paused)
                paused.removeAll()
            }
            if let dom = active.first?.eval.sport, row.eval.sport != dom {
                if let last = pendingShift.last, last.eval.sport != row.eval.sport {
                    active.append(contentsOf: pendingShift)
                    pendingShift.removeAll()
                }
                pendingShift.append(row)
                if let sh0 = pendingShift.first, row.eval.endUnix - sh0.eval.startUnix + 1 >= confirmS {
                    let next = pendingShift
                    let nextCU = row.eval.endUnix
                    flush()
                    active = next
                    causalConfirmU = nextCU
                }
            } else {
                if !pendingShift.isEmpty {
                    active.append(contentsOf: pendingShift)
                    pendingShift.removeAll()
                }
                active.append(row)
            }
        }
        flush()
        return sessions
    }
}

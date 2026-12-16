import Foundation

/// Continuous automatic workout detection & multi-sport classification consuming
/// verified R21 100 Hz primary + R22 Tag-6 25 Hz fallback + R18 firmware telemetry.
/// Preserves protected Sleep, HRV, Recovery, Strain, Calories, and ActivityDetect.
enum ContinuousActivityIntelligence {
    enum SportKind: String, Codable, Equatable, CaseIterable {
        case walking
        case running
        case cycling
        case elliptical
        case rowing
        case strengthTraining = "strength_training"
        case stationaryRest = "stationary_rest"
        case unknown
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

        var id: Int { startUnix }
        var durationS: Int { max(0, endUnix - startUnix + 1) }
    }

    private struct WindowEval {
        let startUnix: Int
        let endUnix: Int
        let sport: SportKind
        let confidence: Double
        let provenance: FirmwareMotionTelemetry.MotionSourceProvenance
        let meanHR: Double
        let meanAccel: Double
        let orientationChanges: Int
        let spectralCPM: Double?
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
        let burstRatio: Double = {
            guard !dynVals.isEmpty else { return 0 }
            let p90 = dynVals[min(dynVals.count - 1, Int(0.90 * Double(dynVals.count)))]
            let med = Stats.median(dynVals)
            return p90 - med
        }()

        let spectralCPM = telemetry.optical.medianSpectralPeakCPM
        let satFrac = Double(telemetry.optical.saturatedSeconds) / Double(windowV18.count)
        if satFrac > 0.70 && meanAccel < 0.08 {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .unknown, confidence: 0.25,
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }
        if (meanAccel < 0.03 && stepSPM < 12.0)
            || (flatFrac >= 0.70 && meanAccel < 0.05 && stepSPM < 12.0 && hrLift < 20.0)
            || (meanAccel < 0.05 && stepSPM < 20.0 && meanGyro < 18.0 && hrLift < 22.0)
            || (stepSPM < 12.0 && orientChanges == 0 && hrLift < 14.0 && meanAccel < 0.09) {
            return WindowEval(startUnix: s0, endUnix: s1, sport: .stationaryRest, confidence: 0.90,
                              provenance: prov, meanHR: meanHR, meanAccel: meanAccel,
                              orientationChanges: orientChanges, spectralCPM: spectralCPM)
        }

        var scores: [SportKind: Double] = Dictionary(uniqueKeysWithValues: SportKind.allCases.map { ($0, 0.0) })
        if (65.0...136.0).contains(stepSPM) && (hrLift >= 12.0 || walkFrac >= 0.35) { scores[.walking, default: 0] += 0.48 }
        if walkFrac >= 0.35 && hrLift >= 10.0 { scores[.walking, default: 0] += 0.38 }
        if (0.05...0.23).contains(meanAccel) && runFrac < 0.15 && stepSPM >= 50.0 { scores[.walking, default: 0] += 0.20 }

        if runFrac >= 0.25 { scores[.running, default: 0] += 0.45 }
        if stepSPM >= 142.0 { scores[.running, default: 0] += 0.42 }
        if meanAccel >= 0.26 && stepSPM >= 120.0 { scores[.running, default: 0] += 0.24 }

        if hrLift >= 20.0 && stepSPM < 18.0 && burstRatio < 0.08 { scores[.cycling, default: 0] += 0.40 }
        if (0.04...0.15).contains(meanAccel) && burstRatio < 0.08 && orientChanges <= 1 { scores[.cycling, default: 0] += 0.34 }
        if (10.0...42.0).contains(meanGyro) || (spectralCPM.map { (60.0...115.0).contains($0) && stepSPM < 18.0 && burstRatio < 0.08 } ?? false) {
            scores[.cycling, default: 0] += 0.26
        }

        if (28.0...95.0).contains(meanGyro) && (0.09...0.26).contains(meanAccel) && burstRatio < 0.10 {
            scores[.elliptical, default: 0] += 0.44
        }
        if (85.0...145.0).contains(stepSPM) && runFrac < 0.10 && walkFrac < 0.40 {
            scores[.elliptical, default: 0] += 0.36
        }

        let zcRows = tag6Rows.compactMap(\.tag6AxisZeroCrossings).filter { $0.count == 3 }
        let zcX = zcRows.isEmpty ? 0.0 : Stats.mean(zcRows.map { Double($0[0]) })
        let zcZ = zcRows.isEmpty ? 0.0 : Stats.mean(zcRows.map { Double($0[2]) })
        if stepSPM < 12.0 && meanGyro >= 42.0 && (0.09...0.32).contains(meanAccel) && burstRatio < 0.08 {
            scores[.rowing, default: 0] += 0.48
        }
        if orientChanges <= 2 && burstRatio < 0.08 && (zcX > zcZ || (spectralCPM.map { (18.0...46.0).contains($0) } ?? false)) {
            scores[.rowing, default: 0] += 0.38
        }

        let nonSmooth = orientChanges >= 1 || burstRatio >= 0.06 || meanGyro < 40.0
        if stepSPM < 42.0 && (orientChanges >= 2 || burstRatio >= 0.08 || (meanAccel >= 0.16 && hrLift >= 15.0 && nonSmooth)) { scores[.strengthTraining, default: 0] += 0.54 }
        if meanGyro >= 18.0 && stepSPM < 35.0 && walkFrac < 0.25 && (orientChanges >= 1 || burstRatio >= 0.08) { scores[.strengthTraining, default: 0] += 0.28 }
        if p90Dyn >= 0.06 && hrLift >= 14.0 && stepSPM < 42.0 { scores[.strengthTraining, default: 0] += 0.22 }
        if meanAccel >= 0.065 && hrLift >= 26.0 && stepSPM < 65.0 && walkFrac < 0.35 && nonSmooth { scores[.strengthTraining, default: 0] += 0.24 }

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

    static func detect(
        samples: [V18Sample],
        imuByUnix: [Int: PhysiologicalFeatureProvider.V21SecondSummary] = [:],
        v22ByUnix: [Int: PhysiologicalFeatureProvider.V22SecondSummary] = [:],
        restingHR: Double = 62.0,
        minimumDurationS: Int = 120,
        maxPauseS: Int = 90
    ) -> [ContinuousSession] {
        var dedup: [Int: V18Sample] = [:]
        for s in samples {
            if let prev = dedup[s.unix], prev.header.recordIndex > s.header.recordIndex { continue }
            dedup[s.unix] = s
        }
        let ordered = dedup.keys.sorted().compactMap { dedup[$0] }
        guard ordered.count >= minimumDurationS else { return [] }

        var windows: [WindowEval] = []
        var idx = 0
        while idx < ordered.count {
            let startU = ordered[idx].unix
            let slice = ordered[idx..<min(ordered.count, idx + 30)].filter { $0.unix - startU < 30 }
            if slice.count >= 20 {
                windows.append(scoreWindow(slice, imuByUnix: imuByUnix, v22ByUnix: v22ByUnix, restingHR: restingHR))
            }
            idx += 30
        }

        var sessions: [ContinuousSession] = []
        var active: [WindowEval] = []
        var paused: [WindowEval] = []
        var pendingShift: [WindowEval] = []
        var onsetBuf: [WindowEval] = []
        var bridgedPauseSeconds = 0

        func refineBoundaries(rawStart: Int, rawEnd: Int) -> (Int, Int) {
            var posMap: [Int: Int] = [:]
            for (idx, s) in ordered.enumerated() { posMap[s.unix] = idx }
            var iStart = posMap[rawStart] ?? 0
            var iEnd = posMap[rawEnd] ?? max(0, ordered.count - 1)
            func isActiveSec(_ i: Int) -> Bool {
                let s = ordered[i]
                let dyn = (s.dynamicAccelG.flatMap { $0.isFinite ? $0 : nil }) ?? 0.0
                let hrOK = (35...220).contains(s.heartRate) && (Double(s.heartRate) - restingHR) >= 24.0
                let gaitOK = s.activityClass == 1 || s.activityClass == 2
                return dyn >= 0.055 || gaitOK || (hrOK && dyn >= 0.030)
            }
            while iStart < iEnd && !isActiveSec(iStart) { iStart += 1 }
            while iEnd > iStart && !isActiveSec(iEnd) { iEnd -= 1 }
            var gap = 0
            var cursor = iStart - 1
            while cursor >= 0 && (ordered[iStart].unix - ordered[cursor].unix) <= 180 {
                if isActiveSec(cursor) { iStart = cursor; gap = 0 }
                else { gap += 1; if gap > 10 { break } }
                cursor -= 1
            }
            return (ordered[iStart].unix, ordered[iEnd].unix)
        }

        func flush() {
            defer { active.removeAll(); paused.removeAll(); pendingShift.removeAll(); bridgedPauseSeconds = 0 }
            guard let first = active.first, let last = active.last,
                  last.endUnix - first.startUnix + 1 >= minimumDurationS else { return }
            let kinds = active.map(\.sport).filter { $0 != .stationaryRest && $0 != .unknown }
            guard let dominant = Dictionary(grouping: kinds, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key else { return }
            let provs = Set(active.map(\.provenance))
            let prov: FirmwareMotionTelemetry.MotionSourceProvenance = provs.contains(.r21Primary) ? .r21Primary : (provs.contains(.r22Tag6Fallback) ? .r22Tag6Fallback : .unavailable)
            let cpms = active.compactMap(\.spectralCPM)
            let confirmU = active[min(active.count - 1, 3)].endUnix
            let (refStart, refEnd) = refineBoundaries(rawStart: first.startUnix, rawEnd: last.endUnix)
            let refDur = refEnd - refStart + 1
            let meanHRVal = Stats.mean(active.map(\.meanHR))
            let netActiveS = max(0, refDur - bridgedPauseSeconds)
            let refSteps = ordered.filter { $0.unix >= refStart && $0.unix <= refEnd }.compactMap(\.stepMotionCounter)
            let stepDeltaVal = (refSteps.first != nil && refSteps.last != nil && refSteps.last! >= refSteps.first!) ? (refSteps.last! - refSteps.first!) : 0
            let lowDriveBrief = (meanHRVal - restingHR) < 28.0 && stepDeltaVal < 80 && netActiveS < 300
            guard refDur >= minimumDurationS && !lowDriveBrief else { return }
            sessions.append(ContinuousSession(
                startUnix: refStart,
                endUnix: refEnd,
                sport: dominant,
                confidence: Stats.mean(active.map(\.confidence)),
                provenance: prov,
                meanHRBPM: Stats.mean(active.map(\.meanHR)),
                meanDynAccelG: Stats.mean(active.map(\.meanAccel)),
                pausedSeconds: bridgedPauseSeconds,
                orientationChanges: active.reduce(0) { $0 + $1.orientationChanges },
                spectralConsistencyCPM: cpms.isEmpty ? nil : Stats.median(cpms),
                confirmedUnix: confirmU,
                detectionLatencyS: max(0, confirmU - refStart)
            ))
        }

        for row in windows {
            let inactive = row.sport == .stationaryRest || row.sport == .unknown
            if active.isEmpty {
                if !inactive {
                    onsetBuf.append(row)
                    if let f = onsetBuf.first, row.endUnix - f.startUnix + 1 >= minimumDurationS {
                        active = onsetBuf
                        onsetBuf.removeAll()
                    }
                } else {
                    onsetBuf.removeAll()
                }
                continue
            }
            if inactive {
                paused.append(row)
                if let p0 = paused.first, row.endUnix - p0.startUnix + 1 > maxPauseS {
                    flush()
                }
                continue
            }
            if !paused.isEmpty {
                bridgedPauseSeconds += paused.reduce(0) { $0 + ($1.endUnix - $1.startUnix + 1) }
                active.append(contentsOf: paused)
                paused.removeAll()
            }
            if let dom = active.first?.sport, row.sport != dom {
                pendingShift.append(row)
                if let sh0 = pendingShift.first, row.endUnix - sh0.startUnix + 1 >= minimumDurationS {
                    let next = pendingShift
                    flush()
                    active = next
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

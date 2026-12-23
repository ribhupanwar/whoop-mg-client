import Foundation

/// Shadow-only Swift parity port of `whoop/titan_lab_v3.py`.
///
/// Provides:
/// - 8 gravity-aligned, 90-degree-XY-rotation-invariant physics features (43-D -> 51-D)
/// - `HybridConformalMahalGate` (class-conditional diagonal Mahalanobis + conformal score)
/// - Two-tier upstream gait veto with `gyro_grav_par_ratio >= 0.50` AND upstream cardio
///   protection (`isCardioUpstream`) so fast rowing/elliptical/cycling are never vetoed
///   as false strength rejections.
///
/// Remains strictly shadow-only (not wired into production classification or #703 CNN).
enum TitanLabV3 {
    static let extraFeatureNames: [String] = [
        "grav_par_ratio",
        "grav_par_skew",
        "grav_par_impulse_asym",
        "grav_par_jerk_ratio",
        "grav_par_pow_low_06_10",
        "grav_par_pow_walk_16_22",
        "grav_par_pow_hi_28_36",
        "gyro_grav_par_ratio",
    ]

    struct HybridConformalMahalGate: Codable, Equatable {
        let scoreThresholds: [String: Double]
        let zcCaps: [String: Double]
        let globalScoreThreshold: Double
        let globalZcCap: Double
        let scoreQuantile: Double
        let zcQuantile: Double
        var wProb: Double = 0.40
        var wMargin: Double = 0.15
        var wZ: Double = 0.45
    }

    struct GaitVetoDecision: Equatable {
        let accepted: Bool
        let reason: String
        let periodS: Double?
        let locomotionProb: Double?
        let pWalkBand: Double?
    }

    /// Extract 8 gravity-aligned physics features matching `whoop/titan_lab_v3.py` 1:1.
    static func extractExtraFeatures(
        ax: [Double],
        ay: [Double],
        az: [Double],
        gxDps: [Double]? = nil,
        gyDps: [Double]? = nil,
        gzDps: [Double]? = nil,
        sampleRateHz: Double = 25.0
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 8, sampleRateHz > 0 else {
            return Array(repeating: 0.0, count: 8)
        }

        var sumX = 0.0, sumY = 0.0, sumZ = 0.0
        for i in 0..<n {
            sumX += ax[i]
            sumY += ay[i]
            sumZ += az[i]
        }
        let invN = 1.0 / Double(n)
        let mx = sumX * invN
        let my = sumY * invN
        let mz = sumZ * invN
        let rawGN = sqrt(mx * mx + my * my + mz * mz)
        let gn = rawGN == 0.0 ? 1.0 : rawGN
        let egx = mx / gn
        let egy = my / gn
        let egz = mz / gn

        var daPar = [Double](repeating: 0.0, count: n)
        var totSq = 0.0
        var parSq = 0.0
        var posImp = 0.0
        var negImp = 0.0
        for i in 0..<n {
            let dx = ax[i] - mx
            let dy = ay[i] - my
            let dz = az[i] - mz
            let p = dx * egx + dy * egy + dz * egz
            daPar[i] = p
            parSq += p * p
            totSq += dx * dx + dy * dy + dz * dz
            if p > 0.0 {
                posImp += p
            } else {
                negImp -= p
            }
        }

        let parRms = sqrt(parSq * invN)
        let totRms = max(1e-6, sqrt(totSq * invN))
        let parRatio = parRms / totRms
        let cubeSum = daPar.reduce(0.0) { $0 + $1 * $1 * $1 }
        let skewPar = (cubeSum * invN) / max(1e-6, parRms * parRms * parRms)
        let impulseAsym = (posImp - negImp) * invN

        var jParSum = 0.0
        var jTotSum = 0.0
        for i in 1..<n {
            jParSum += abs(daPar[i] - daPar[i - 1])
            let ddx = ax[i] - ax[i - 1]
            let ddy = ay[i] - ay[i - 1]
            let ddz = az[i] - az[i - 1]
            jTotSum += sqrt(ddx * ddx + ddy * ddy + ddz * ddz)
        }
        let jerkDenom = Double(n - 1)
        let jerkRatio = (jParSum / jerkDenom) / max(1e-6, jTotSum / jerkDenom)

        func dftPower(_ freqHz: Double) -> Double {
            let step = 2.0 * Double.pi * freqHz / sampleRateHz
            var re = 0.0
            var im = 0.0
            for k in 0..<n {
                let ang = step * Double(k)
                re += daPar[k] * cos(ang)
                im += daPar[k] * sin(ang)
            }
            return re * re + im * im
        }

        let pLow = dftPower(0.6) + dftPower(0.8) + dftPower(1.0)
        let pWalk = dftPower(1.6) + dftPower(1.8) + dftPower(2.0) + dftPower(2.2)
        let pHi = dftPower(2.8) + dftPower(3.2) + dftPower(3.6)
        let pTot = pLow + pWalk + pHi + 1e-9

        var gParRatio = 0.0
        if let gx = gxDps, let gy = gyDps, let gz = gzDps,
           min(gx.count, min(gy.count, gz.count)) >= n {
            var gParSq = 0.0
            var gTotSq = 0.0
            for i in 0..<n {
                let gp = gx[i] * egx + gy[i] * egy + gz[i] * egz
                gParSq += gp * gp
                gTotSq += gx[i] * gx[i] + gy[i] * gy[i] + gz[i] * gz[i]
            }
            gParRatio = sqrt(gParSq * invN) / max(1e-6, sqrt(gTotSq * invN))
        }

        return [
            parRatio,
            skewPar,
            impulseAsym,
            jerkRatio,
            pLow / pTot,
            pWalk / pTot,
            pHi / pTot,
            gParRatio,
        ]
    }

    static func hybridNonconformityScore(
        pTop: Double,
        margin: Double,
        zClass: Double,
        wProb: Double = 0.40,
        wMargin: Double = 0.15,
        wZ: Double = 0.45
    ) -> Double {
        let p = max(0.0, min(1.0, pTop))
        let m = max(0.0, min(1.0, margin))
        let zTerm = zClass.isFinite ? (min(6.0, max(0.0, zClass)) / 3.0) : 2.0
        return wProb * (1.0 - p) + wMargin * (1.0 - m) + wZ * zTerm
    }

    static func acceptHybridConformalMahal(
        topLabel: String,
        pTop: Double,
        margin: Double,
        zClass: Double,
        gate: HybridConformalMahalGate
    ) -> (accepted: Bool, score: Double, reason: String) {
        guard !topLabel.isEmpty, topLabel != "unknown" else {
            return (false, .infinity, "unknown_top_label")
        }
        let sc = hybridNonconformityScore(
            pTop: pTop, margin: margin, zClass: zClass,
            wProb: gate.wProb, wMargin: gate.wMargin, wZ: gate.wZ
        )
        let zcCap = gate.zcCaps[topLabel] ?? gate.globalZcCap
        guard zClass.isFinite, zClass <= zcCap else {
            return (false, sc, "class_mahalanobis_fence")
        }
        let scThr = gate.scoreThresholds[topLabel] ?? gate.globalScoreThreshold
        guard sc <= scThr else {
            return (false, sc, "conformal_nonconformity")
        }
        return (true, sc, "accepted")
    }

    static func evaluateGymSetWithGaitVeto(
        isPeriodicSet: Bool,
        periodS: Double?,
        locomotionProb: Double? = nil,
        pWalkBand: Double? = nil,
        gyroGravParRatio: Double? = nil,
        hardGaitPeriodS: Double = 1.15,
        borderlinePeriodS: Double = 1.35,
        borderlineLocoProb: Double = 0.40,
        borderlinePWalkMin: Double? = nil,
        borderlineGyroGravParMin: Double? = 0.50,
        isCardioUpstream: Bool = false
    ) -> GaitVetoDecision {
        if isCardioUpstream {
            return GaitVetoDecision(
                accepted: false, reason: "upstream_cardio_preserved",
                periodS: periodS, locomotionProb: locomotionProb, pWalkBand: pWalkBand
            )
        }
        guard isPeriodicSet else {
            return GaitVetoDecision(
                accepted: false, reason: "not_periodic",
                periodS: nil, locomotionProb: locomotionProb, pWalkBand: pWalkBand
            )
        }
        guard let period = periodS, period.isFinite else {
            return GaitVetoDecision(
                accepted: true, reason: "accepted_no_period",
                periodS: nil, locomotionProb: locomotionProb, pWalkBand: pWalkBand
            )
        }
        if period < hardGaitPeriodS {
            return GaitVetoDecision(
                accepted: false, reason: "gait_cadence_veto",
                periodS: period, locomotionProb: locomotionProb, pWalkBand: pWalkBand
            )
        }
        if period <= borderlinePeriodS, let loco = locomotionProb, loco >= borderlineLocoProb {
            let pWalkOK = borderlinePWalkMin.map { minP in
                (pWalkBand ?? -1.0) >= minP
            } ?? true
            let gparOK = borderlineGyroGravParMin.map { minG in
                guard let g = gyroGravParRatio, g.isFinite else { return false }
                return g >= minG
            } ?? true
            if pWalkOK && gparOK {
                return GaitVetoDecision(
                    accepted: false, reason: "borderline_ambulation_veto",
                    periodS: period, locomotionProb: locomotionProb, pWalkBand: pWalkBand
                )
            }
        }
        return GaitVetoDecision(
            accepted: true, reason: "accepted_gym_set",
            periodS: period, locomotionProb: locomotionProb, pWalkBand: pWalkBand
        )
    }

    /// Temporal multi-window gait veto requiring sustained locomotion context
    /// across trailing windows before rejecting a borderline candidate gym set.
    /// Avoids single-window spikes while preserving upstream cardio protection.
    static func evaluateTemporalGymGaitVeto(
        isPeriodicSet: Bool,
        periodS: Double?,
        trailingLocomotionProbs: [Double],
        gyroGravParRatio: Double? = nil,
        borderlineLocoProb: Double = 0.40,
        borderlineGyroGravParMin: Double? = 0.50,
        minContextWindows: Int = 2,
        isCardioUpstream: Bool = false
    ) -> GaitVetoDecision {
        let valid = trailingLocomotionProbs.filter(\.isFinite)
        let sustainedLoco: Double? = valid.count >= max(1, minContextWindows)
            ? (valid.reduce(0.0, +) / Double(valid.count))
            : nil
        return evaluateGymSetWithGaitVeto(
            isPeriodicSet: isPeriodicSet,
            periodS: periodS,
            locomotionProb: sustainedLoco,
            gyroGravParRatio: gyroGravParRatio,
            borderlineLocoProb: borderlineLocoProb,
            borderlineGyroGravParMin: borderlineGyroGravParMin,
            isCardioUpstream: isCardioUpstream
        )
    }
}

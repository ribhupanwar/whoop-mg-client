import Foundation

/// Orientation assumption for wrist-worn inertial feature extraction.
enum TitanOrientationMode: String, Codable, Equatable {
    case wristStandard = "wrist_standard"
    case mountInvariant = "mount_invariant"
}

/// Level-1 hierarchical movement taxonomy.
enum TitanActivityFamily: String, Codable, Equatable {
    case rest
    case dailyMovement = "daily_movement"
    case locomotion
    case cyclicCardio = "cyclic_cardio"
    case strengthTraining = "strength_training"
    case unknown
}

/// Level-2 canonical sport/activity taxonomy (shadow-gated unless independently promoted).
enum TitanSportSublabel: String, Codable, Equatable, CaseIterable {
    case stationaryRest = "stationary_rest"
    case dailyChores = "daily_chores"
    case walking
    case running
    case treadmillRunning = "treadmill_running"
    case cycling
    case indoorCycling = "indoor_cycling"
    case outdoorCycling = "outdoor_cycling"
    case elliptical
    case rowing
    case stairClimbing = "stair_climbing"
    case strengthTraining = "strength_training"
    case otherActivity = "other_activity"
    case unknown

    var family: TitanActivityFamily {
        switch self {
        case .stationaryRest:
            return .rest
        case .dailyChores, .otherActivity:
            return .dailyMovement
        case .walking, .running, .treadmillRunning, .stairClimbing:
            return .locomotion
        case .cycling, .indoorCycling, .outdoorCycling, .elliptical, .rowing:
            return .cyclicCardio
        case .strengthTraining:
            return .strengthTraining
        case .unknown:
            return .unknown
        }
    }

    static func fromExportName(_ raw: String) -> TitanSportSublabel? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "walking": return .walking
        case "running": return .running
        case "treadmill running": return .treadmillRunning
        case "cycling": return .cycling
        case "spin", "indoor cycling": return .indoorCycling
        case "mountain biking": return .outdoorCycling
        case "elliptical": return .elliptical
        case "rowing": return .rowing
        case "stairmaster": return .stairClimbing
        case "weightlifting", "strength trainer", "functional fitness": return .strengthTraining
        case "other": return .otherActivity
        default: return nil
        }
    }
}

struct TitanFeatureVector: Equatable {
    let features: [Double]
    let postureEg: (Double, Double, Double)
    let hasGyro: Bool
    let orientationMode: TitanOrientationMode

    static func == (lhs: TitanFeatureVector, rhs: TitanFeatureVector) -> Bool {
        lhs.features == rhs.features
            && lhs.postureEg.0 == rhs.postureEg.0
            && lhs.postureEg.1 == rhs.postureEg.1
            && lhs.postureEg.2 == rhs.postureEg.2
            && lhs.hasGyro == rhs.hasGyro
            && lhs.orientationMode == rhs.orientationMode
    }
}

struct TitanPrototype: Equatable {
    let unitEmb: [Double]
    let weightedZ: [Double]
    let postureEg: (Double, Double, Double)

    static func == (lhs: TitanPrototype, rhs: TitanPrototype) -> Bool {
        lhs.unitEmb == rhs.unitEmb
            && lhs.weightedZ == rhs.weightedZ
            && lhs.postureEg.0 == rhs.postureEg.0
            && lhs.postureEg.1 == rhs.postureEg.1
            && lhs.postureEg.2 == rhs.postureEg.2
    }
}

struct TitanClassLimits: Equatable {
    let nCal: Int
    let minScore: Double
    let minMargin: Double
    let maxZRms: Double
}

struct TitanPrototypeBundle {
    let mu: [Double]
    let sd: [Double]
    let fw: [Double]
    let wGlobal: [Double]
    let prototypes: [String: [TitanPrototype]]
    let distLambda: Double
    let gammaPosture: Double
    let topK: Int
    let limits: [String: TitanClassLimits]
}

struct TitanPrediction: Equatable {
    let acceptedLabel: String?
    let topLabel: String
    let score: Double
    let margin: Double
    let probability: Double
    let zRms: Double
    let rejectedReason: String?
}

/// STRAP TITAN Next-Generation Local Activity Intelligence (Shadow / Research).
/// Bit-exact behavioral parity target with `whoop/titan_activity_intelligence.py`.
enum TitanActivityIntelligence {

    private static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        var sum = 0.0
        for v in values { sum += v }
        return sum / Double(values.count)
    }

    private static func pvariance(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let m = mean(values)
        var acc = 0.0
        for v in values {
            let d = v - m
            acc += d * d
        }
        return acc / Double(values.count)
    }

    static func l2Normalize(_ vec: [Double]) -> [Double] {
        var sq = 0.0
        for v in vec { sq += v * v }
        let n = sq.squareRoot()
        guard n > 1e-12 else { return [Double](repeating: 0.0, count: vec.count) }
        return vec.map { $0 / n }
    }

    private static func goertzelBandPowers(
        signal: [Double],
        sampleRateHz: Double,
        bands: [(Double, Double)],
        downsampleAbove: Int = 200
    ) -> [Double] {
        let n = signal.count
        guard n >= 8, sampleRateHz > 0.0 else {
            return [Double](repeating: 0.0, count: bands.count)
        }
        let m = mean(signal)
        let centered = signal.map { $0 - m }
        let step = n > downsampleAbove ? 2 : 1
        var out: [Double] = []
        out.reserveCapacity(bands.count)
        for (fLo, fHi) in bands {
            var pBand = 0.0
            for f in [fLo, 0.5 * (fLo + fHi), fHi] {
                let w = Double(step) * (2.0 * Double.pi * f / sampleRateHz)
                let cs = cos(w)
                let sn = sin(w)
                var cr = 1.0, sr = 0.0, re = 0.0, im = 0.0
                var i = 0
                while i < n {
                    let v = centered[i]
                    re += v * cr
                    im += v * sr
                    let nextCr = cr * cs - sr * sn
                    sr = cr * sn + sr * cs
                    cr = nextCr
                    i += step
                }
                pBand += re * re + im * im
            }
            out.append(pBand)
        }
        return out
    }

    private static func dominantPCAAxis(
        dx: [Double], dy: [Double], dz: [Double], iterations: Int = 18
    ) -> ((Double, Double, Double), Double) {
        let n = dx.count
        guard n > 0 else { return ((1.0, 0.0, 0.0), 0.0) }
        let cxx = mean(dx.map { $0 * $0 })
        let cyy = mean(dy.map { $0 * $0 })
        let czz = mean(dz.map { $0 * $0 })
        var sxy = 0.0, sxz = 0.0, syz = 0.0
        for i in 0..<n {
            sxy += dx[i] * dy[i]
            sxz += dx[i] * dz[i]
            syz += dy[i] * dz[i]
        }
        let cxy = sxy / Double(n)
        let cxz = sxz / Double(n)
        let cyz = syz / Double(n)
        var ux = 1.0, uy = 0.5, uz = 0.25
        for _ in 0..<iterations {
            let nx = cxx * ux + cxy * uy + cxz * uz
            let ny = cxy * ux + cyy * uy + cyz * uz
            let nz = cxz * ux + cyz * uy + czz * uz
            let nm = (nx * nx + ny * ny + nz * nz).squareRoot()
            if nm <= 1e-12 { break }
            ux = nx / nm; uy = ny / nm; uz = nz / nm
        }
        let lam1 = max(
            0.0,
            ux * (cxx * ux + cxy * uy + cxz * uz)
                + uy * (cxy * ux + cyy * uy + cyz * uz)
                + uz * (cxz * ux + cyz * uy + czz * uz)
        )
        return ((ux, uy, uz), lam1)
    }

    /// Extract TITAN 37-D (6-axis) or 29-D (accel-only) strength features matching Python verbatim.
    static func extractGymFeatures(
        ax: [Double],
        ay: [Double],
        az: [Double],
        gxDps: [Double]? = nil,
        gyDps: [Double]? = nil,
        gzDps: [Double]? = nil,
        sampleRateHz: Double = 50.0,
        orientationMode: TitanOrientationMode = .wristStandard
    ) -> TitanFeatureVector {
        let n = min(ax.count, ay.count, az.count)
        let hasG: Bool = {
            guard let gx = gxDps, let gy = gyDps, let gz = gzDps else { return false }
            return min(gx.count, gy.count, gz.count) >= n
        }()
        guard n >= 12, sampleRateHz > 0.0 else {
            return TitanFeatureVector(
                features: [Double](repeating: 0.0, count: hasG ? 37 : 29),
                postureEg: (0.0, 0.0, 1.0),
                hasGyro: hasG,
                orientationMode: orientationMode
            )
        }
        let trim = n >= 120 ? Int(0.10 * Double(n)) : 0
        let s0 = trim
        let s1 = n - trim
        let m = max(1, s1 - s0)
        let axc = Array(ax[s0..<s1])
        let ayc = Array(ay[s0..<s1])
        let azc = Array(az[s0..<s1])
        let mx = mean(axc), my = mean(ayc), mz = mean(azc)
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)

        var dx = [Double](), dy = [Double](), dz = [Double]()
        dx.reserveCapacity(m); dy.reserveCapacity(m); dz.reserveCapacity(m)
        for i in 0..<m {
            dx.append(axc[i] - mx)
            dy.append(ayc[i] - my)
            dz.append(azc[i] - mz)
        }
        let vxR = mean(dx.map { $0 * $0 }).squareRoot()
        let vyR = mean(dy.map { $0 * $0 }).squareRoot()
        let vzR = mean(dz.map { $0 * $0 }).squareRoot()
        let totA = max(1e-6, (vxR * vxR + vyR * vyR + vzR * vzR).squareRoot())

        var aPar = [Double](), amag = [Double]()
        aPar.reserveCapacity(m); amag.reserveCapacity(m)
        for i in 0..<m {
            aPar.append(dx[i] * eg.0 + dy[i] * eg.1 + dz[i] * eg.2)
            amag.append((dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i]).squareRoot())
        }
        let parRms = mean(aPar.map { $0 * $0 }).squareRoot()
        let hRms = max(0.0, totA * totA - parRms * parRms).squareRoot()
        let (u1, lam1) = dominantPCAAxis(dx: dx, dy: dy, dz: dz)
        let u1Grav = abs(u1.0 * eg.0 + u1.1 * eg.1 + u1.2 * eg.2)

        let signed = orientationMode == .wristStandard
        let posture = signed ? [eg.0, eg.1, eg.2] : [abs(eg.0), abs(eg.1), abs(eg.2)].sorted(by: >)
        let axFr = signed ? [vxR / totA, vyR / totA, vzR / totA] : [vxR / totA, vyR / totA, vzR / totA].sorted(by: >)

        let wb = max(4, Int((0.8 * sampleRateHz).rounded()))
        var psx = [Double](repeating: 0.0, count: m + 1)
        var psy = [Double](repeating: 0.0, count: m + 1)
        var psz = [Double](repeating: 0.0, count: m + 1)
        for i in 0..<m {
            psx[i + 1] = psx[i] + axc[i]
            psy[i + 1] = psy[i] + ayc[i]
            psz[i + 1] = psz[i] + azc[i]
        }
        var bx = [Double](), by = [Double](), bz = [Double]()
        bx.reserveCapacity(m); by.reserveCapacity(m); bz.reserveCapacity(m)
        var dots = [Double]()
        dots.reserveCapacity(m)
        for i in 0..<m {
            let winLen = Double(min(wb, i + 1))
            let lo = max(0, i + 1 - wb)
            let vx = (psx[i + 1] - psx[lo]) / winLen
            let vy = (psy[i + 1] - psy[lo]) / winLen
            let vz = (psz[i + 1] - psz[lo]) / winLen
            bx.append(vx); by.append(vy); bz.append(vz)
            let bm = max(1e-6, (vx * vx + vy * vy + vz * vz).squareRoot())
            dots.append(max(-1.0, min(1.0, (vx * eg.0 + vy * eg.1 + vz * eg.2) / bm)))
        }
        let tiltStd = (pvariance(bx) + pvariance(by) + pvariance(bz)).squareRoot()
        dots.sort()
        let tiltDeg = (acos(dots[max(0, Int(0.05 * Double(m)))]) - acos(dots[min(m - 1, Int(0.95 * Double(m)))])) / Double.pi

        let aps = aPar.sorted()
        let ap95 = aps[min(m - 1, Int(0.95 * Double(m)))]
        let ap05 = aps[Int(0.05 * Double(m))]
        let apAsym = (ap95 - abs(ap05)) / max(1e-4, ap95 + abs(ap05))
        let fourth = mean(aPar.map { let v2 = $0 * $0; return v2 * v2 })
        let apKurt = min(8.0, fourth / max(1e-8, pow(parRms, 4)) - 3.0)
        let quiet = Double(amag.filter { $0 < 0.05 }.count) / Double(m)
        let dj = max(1, Int((0.08 * sampleRateHz).rounded()))
        let jerk: Double = {
            guard m > dj else { return 0.0 }
            var acc = 0.0
            for i in dj..<m {
                let d = aPar[i] - aPar[i - dj]
                acc += d * d
            }
            return (acc / Double(m - dj)).squareRoot() / totA
        }()

        let rho = exp(-1.0 / (0.65 * sampleRateRateOr(sampleRateHz)))
        let scv = (1.0 / sampleRateHz) * 6.0
        var vp = 0.0
        var vps = [Double]()
        vps.reserveCapacity(m)
        for a in aPar {
            vp = rho * vp + a * scv
            vps.append(vp)
        }
        let vpss = vps.sorted()
        let vpRms = mean(vps.map { $0 * $0 }).squareRoot()
        let vpAsym = (vpss[min(m - 1, Int(0.9 * Double(m)))] - vpss[m / 2]) / max(
            1e-6, vpss[min(m - 1, Int(0.9 * Double(m)))] - vpss[Int(0.1 * Double(m))]
        )

        let bands = [(0.18, 0.38), (0.38, 0.72), (0.72, 1.35), (1.35, 2.50)]
        let ps = goertzelBandPowers(signal: aPar, sampleRateHz: sampleRateHz, bands: bands)
        let pt = max(1e-9, ps.reduce(0.0, +))
        let ms = mean(aPar)
        let c = aPar.map { $0 - ms }
        let es = c.reduce(0.0) { $0 + $1 * $1 }
        var acfs = [Double]()
        for sec in [0.4, 0.8, 1.4, 2.2] {
            let lag = Int((sec * sampleRateHz).rounded())
            if m > lag && lag > 0 && es > 1e-9 {
                var num = 0.0
                for i in lag..<m { num += c[i] * c[i - lag] }
                acfs.append(num / es)
            } else {
                acfs.append(0.0)
            }
        }

        var core: [Double] = [gm]
        core.append(contentsOf: posture)
        core.append(contentsOf: axFr)
        core.append(contentsOf: [
            parRms / totA,
            hRms / totA,
            lam1 / (totA * totA),
            u1Grav,
            log1p(totA),
            log1p(parRms),
            tiltStd,
            tiltDeg,
            apAsym,
            apKurt,
            quiet,
            jerk,
            min(3.0, vpRms),
            vpAsym,
        ])
        core.append(contentsOf: ps.map { $0 / pt })
        core.append(contentsOf: acfs)

        let egOut: (Double, Double, Double) = signed
            ? eg
            : (posture[0], posture[1], posture[2])

        guard hasG, let gx = gxDps, let gy = gyDps, let gz = gzDps else {
            return TitanFeatureVector(features: core, postureEg: egOut, hasGyro: false, orientationMode: orientationMode)
        }
        let gxc = Array(gx[s0..<s1]), gyc = Array(gy[s0..<s1]), gzc = Array(gz[s0..<s1])
        let (vg, _) = dominantPCAAxis(dx: gxc, dy: gyc, dz: gzc)
        let grx = mean(gxc.map { $0 * $0 }).squareRoot()
        let gry = mean(gyc.map { $0 * $0 }).squareRoot()
        let grz = mean(gzc.map { $0 * $0 }).squareRoot()
        let gRms = max(1e-2, (grx * grx + gry * gry + grz * grz).squareRoot())
        var gPar = [Double]()
        gPar.reserveCapacity(m)
        for i in 0..<m { gPar.append(gxc[i] * eg.0 + gyc[i] * eg.1 + gzc[i] * eg.2) }
        let gpRms = mean(gPar.map { $0 * $0 }).squareRoot()
        let gAx = signed
            ? [grx / gRms, gry / gRms, grz / gRms]
            : [grx / gRms, gry / gRms, grz / gRms].sorted(by: >)

        var feats = core
        feats.append(contentsOf: [
            log1p(gRms / 10.0),
            min(10.0, gRms / (100.0 * max(0.03, totA))),
            gpRms / gRms,
            abs(vg.0 * eg.0 + vg.1 * eg.1 + vg.2 * eg.2),
            abs(vg.0 * u1.0 + vg.1 * u1.1 + vg.2 * u1.2),
        ])
        feats.append(contentsOf: gAx)
        return TitanFeatureVector(features: feats, postureEg: egOut, hasGyro: true, orientationMode: orientationMode)
    }

    private static func sampleRateRateOr(_ hz: Double) -> Double { max(1e-6, hz) }

    /// Extract coordinate-free 43-D (6-axis) or 28-D (accel-only) continuous cardio/daily features.
    static func extractCardioFeatures(
        ax: [Double],
        ay: [Double],
        az: [Double],
        gxDps: [Double]? = nil,
        gyDps: [Double]? = nil,
        gzDps: [Double]? = nil,
        sampleRateHz: Double = 10.0
    ) -> TitanFeatureVector {
        let n = min(ax.count, ay.count, az.count)
        let hasG: Bool = {
            guard let gx = gxDps, let gy = gyDps, let gz = gzDps else { return false }
            return min(gx.count, gy.count, gz.count) >= n
        }()
        guard n >= 10, sampleRateHz > 0.0 else {
            return TitanFeatureVector(
                features: [Double](repeating: 0.0, count: hasG ? 43 : 28),
                postureEg: (1.0, 0.0, 0.0),
                hasGyro: hasG,
                orientationMode: .mountInvariant
            )
        }
        let axN = Array(ax.prefix(n)), ayN = Array(ay.prefix(n)), azN = Array(az.prefix(n))
        let mx = mean(axN), my = mean(ayN), mz = mean(azN)
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)
        let egS = [abs(eg.0), abs(eg.1), abs(eg.2)].sorted(by: >)

        var dx = [Double](), dy = [Double](), dz = [Double]()
        var aPar = [Double](), amag = [Double](), araw = [Double]()
        dx.reserveCapacity(n); dy.reserveCapacity(n); dz.reserveCapacity(n)
        aPar.reserveCapacity(n); amag.reserveCapacity(n); araw.reserveCapacity(n)
        for i in 0..<n {
            let x = axN[i] - mx, y = ayN[i] - my, z = azN[i] - mz
            dx.append(x); dy.append(y); dz.append(z)
            aPar.append(x * eg.0 + y * eg.1 + z * eg.2)
            amag.append((x * x + y * y + z * z).squareRoot())
            araw.append((axN[i] * axN[i] + ayN[i] * ayN[i] + azN[i] * azN[i]).squareRoot())
        }
        let parRms = mean(aPar.map { $0 * $0 }).squareRoot()
        let totRms = mean((0..<n).map { dx[$0] * dx[$0] + dy[$0] * dy[$0] + dz[$0] * dz[$0] }).squareRoot()
        let hRms = max(0.0, totRms * totRms - parRms * parRms).squareRoot()
        let jerkA: Double = {
            guard n > 1 else { return 0.0 }
            var s = 0.0
            for i in 1..<n { let d = amag[i] - amag[i - 1]; s += d * d }
            return (s / Double(n - 1)).squareRoot()
        }()
        let arawRms = mean(araw.map { $0 * $0 }).squareRoot()
        let crestA = (araw.max() ?? 0.0) / max(1e-6, arawRms)

        let bands = [(0.15, 0.45), (0.45, 1.10), (1.10, 2.10), (2.10, 4.20)]
        let psA = goertzelBandPowers(signal: aPar, sampleRateHz: sampleRateHz, bands: bands, downsampleAbove: 1200)
        let psM = goertzelBandPowers(signal: amag, sampleRateHz: sampleRateHz, bands: bands, downsampleAbove: 1200)
        let ptA = max(1e-9, psA.reduce(0.0, +))
        let ptM = max(1e-9, psM.reduce(0.0, +))

        func acfVec(_ sig: [Double]) -> [Double] {
            let ms = mean(sig)
            let c = sig.map { $0 - ms }
            let e = c.reduce(0.0) { $0 + $1 * $1 }
            var out = [Double]()
            for s in [0.3, 0.5, 0.8, 1.2, 2.0] {
                let lag = Int((s * sampleRateHz).rounded())
                if n > lag && lag > 0 && e > 1e-9 {
                    var num = 0.0
                    for i in lag..<n { num += c[i] * c[i - lag] }
                    out.append(num / e)
                } else {
                    out.append(0.0)
                }
            }
            return out
        }

        let baseA: [Double] = [
            egS[0], egS[1], egS[2],
            log1p(gm),
            log1p(mean(araw)),
            log1p(totRms),
            log1p(parRms),
            log1p(hRms),
            parRms / max(1e-4, totRms),
            log1p(jerkA),
            crestA,
        ]
        guard hasG, let gx = gxDps, let gy = gyDps, let gz = gzDps else {
            var feats = baseA
            feats.append(contentsOf: psA.map { $0 / ptA })
            feats.append(contentsOf: psM.map { $0 / ptM })
            feats.append(contentsOf: acfVec(aPar))
            feats.append(contentsOf: acfVec(amag))
            return TitanFeatureVector(
                features: Array(feats.prefix(28)),
                postureEg: (egS[0], egS[1], egS[2]),
                hasGyro: false,
                orientationMode: .mountInvariant
            )
        }
        var gmag = [Double](), gPar = [Double]()
        gmag.reserveCapacity(n); gPar.reserveCapacity(n)
        for i in 0..<n {
            gmag.append((gx[i] * gx[i] + gy[i] * gy[i] + gz[i] * gz[i]).squareRoot())
            gPar.append(gx[i] * eg.0 + gy[i] * eg.1 + gz[i] * eg.2)
        }
        let gRms = mean(gmag.map { $0 * $0 }).squareRoot()
        let gpRms = mean(gPar.map { $0 * $0 }).squareRoot()
        let jerkG: Double = {
            guard n > 1 else { return 0.0 }
            var s = 0.0
            for i in 1..<n { let d = gmag[i] - gmag[i - 1]; s += d * d }
            return (s / Double(n - 1)).squareRoot()
        }()
        let crestG = gRms > 1e-6 ? (gmag.max() ?? 0.0) / max(1e-6, gRms) : 1.0
        let psG = goertzelBandPowers(signal: gmag, sampleRateHz: sampleRateHz, bands: bands, downsampleAbove: 1200)
        let ptG = max(1e-9, psG.reduce(0.0, +))

        var feats = baseA
        feats.append(contentsOf: [
            log1p(gRms),
            log1p(gpRms),
            gpRms / max(1e-4, gRms),
            log1p(jerkG),
            crestG,
        ])
        feats.append(contentsOf: psA.map { $0 / ptA })
        feats.append(contentsOf: psM.map { $0 / ptM })
        feats.append(contentsOf: psG.map { $0 / ptG })
        feats.append(contentsOf: acfVec(aPar))
        feats.append(contentsOf: acfVec(amag))
        feats.append(contentsOf: acfVec(gmag))
        return TitanFeatureVector(
            features: feats,
            postureEg: (egS[0], egS[1], egS[2]),
            hasGyro: true,
            orientationMode: .mountInvariant
        )
    }

    static func kMedoidsPrototypes(_ items: [TitanPrototype], kMax: Int) -> [TitanPrototype] {
        let n = items.count
        guard n > 0 else { return [] }
        let kCap = max(1, kMax)
        if n <= kCap { return items }
        let d = items[0].unitEmb.count
        let meanU = l2Normalize((0..<d).map { j in mean(items.map { $0.unitEmb[j] }) })
        var first = 0
        var bestMeanDot = -Double.infinity
        for i in 0..<n {
            let dot = zip(items[i].unitEmb, meanU).reduce(0.0) { $0 + $1.0 * $1.1 }
            if dot > bestMeanDot { bestMeanDot = dot; first = i }
        }
        var centers = [items[first].unitEmb]
        var chosen: Set<Int> = [first]
        for _ in 0..<(kCap - 1) {
            var nxt = -1
            var worstMaxSim = Double.infinity
            for i in 0..<n where !chosen.contains(i) {
                let maxSim = centers.map { c in zip(items[i].unitEmb, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? -Double.infinity
                if maxSim < worstMaxSim { worstMaxSim = maxSim; nxt = i }
            }
            guard nxt >= 0 else { break }
            chosen.insert(nxt)
            centers.append(items[nxt].unitEmb)
        }
        let sortedChosen = chosen.sorted()
        var out: [TitanPrototype] = []
        for _ in 0..<5 {
            var buckets = [[TitanPrototype]](repeating: [], count: centers.count)
            for it in items {
                var bi = 0, bestS = -Double.infinity
                for ci in 0..<centers.count {
                    let s = zip(it.unitEmb, centers[ci]).reduce(0.0) { $0 + $1.0 * $1.1 }
                    if s > bestS { bestS = s; bi = ci }
                }
                buckets[bi].append(it)
            }
            out = []
            for (ci, b) in buckets.enumerated() {
                if !b.isEmpty {
                    let ue = l2Normalize((0..<d).map { j in mean(b.map { $0.unitEmb[j] }) })
                    let wz = (0..<d).map { j in mean(b.map { $0.weightedZ[j] }) }
                    let egN = l2Normalize([
                        mean(b.map { $0.postureEg.0 }),
                        mean(b.map { $0.postureEg.1 }),
                        mean(b.map { $0.postureEg.2 }),
                    ])
                    out.append(TitanPrototype(unitEmb: ue, weightedZ: wz, postureEg: (egN[0], egN[1], egN[2])))
                } else {
                    out.append(items[sortedChosen[ci]])
                }
            }
            centers = out.map(\.unitEmb)
        }
        return Array(out.prefix(kCap))
    }

    static func fitClassifier(
        samplesByLabel: [String: [TitanFeatureVector]],
        kPerClass: Int = 16,
        floorW: Double = 0.40,
        capW: Double = 2.40,
        distLambda: Double = 0.08,
        gammaPosture: Double = 0.45,
        topK: Int = 3
    ) -> TitanPrototypeBundle {
        var nonEmpty: [String: [TitanFeatureVector]] = [:]
        for (c, vs) in samplesByLabel where !vs.isEmpty { nonEmpty[c] = vs }
        let allFv = nonEmpty.values.flatMap { $0 }
        guard let first = allFv.first, !first.features.isEmpty,
              allFv.allSatisfy({
                  $0.features.count == first.features.count && $0.hasGyro == first.hasGyro
                      && $0.orientationMode == first.orientationMode
              }) else {
            return TitanPrototypeBundle(mu: [], sd: [], fw: [], wGlobal: [], prototypes: [:],
                                        distLambda: distLambda, gammaPosture: gammaPosture, topK: topK, limits: [:])
        }
        let d = first.features.count
        let mu = (0..<d).map { i in mean(allFv.map { $0.features[i] }) }
        let sd = (0..<d).map { i in
            max(1e-6, mean(allFv.map { let v = $0.features[i] - mu[i]; return v * v }).squareRoot())
        }
        var zBy: [String: [([Double], (Double, Double, Double))]] = [:]
        for (c, vs) in nonEmpty {
            zBy[c] = vs.map { fv in ((0..<d).map { (fv.features[$0] - mu[$0]) / sd[$0] }, fv.postureEg) }
        }
        let cMeans = zBy.mapValues { zs in (0..<d).map { i in mean(zs.map { $0.0[i] }) } }
        let zAll = zBy.values.flatMap { $0.map(\.0) }
        let gMean = (0..<d).map { i in mean(zAll.map { $0[i] }) }
        let nTot = Double(max(1, allFv.count))
        let prior = max(0.20, min(1.0, 24.0 / nTot))
        var fw: [Double] = []; fw.reserveCapacity(d)
        for i in 0..<d {
            if sd[i] <= 1e-5 { fw.append(0.0); continue }
            var bVar = 0.0, wVar = 0.0
            for (c, zs) in zBy {
                let cm = cMeans[c]![i]
                bVar += Double(zs.count) * (cm - gMean[i]) * (cm - gMean[i])
                for (z, _) in zs { wVar += (z[i] - cm) * (z[i] - cm) }
            }
            fw.append(min(capW, max(floorW, ((bVar / nTot) / ((wVar / nTot) + prior)).squareRoot())))
        }
        let wBy = zBy.mapValues { zs in zs.map { (z, eg) in ((0..<d).map { z[$0] * fw[$0] }, eg) } }
        let wAll = wBy.values.flatMap { $0.map(\.0) }
        let wGlobal = (0..<d).map { i in mean(wAll.map { $0[i] }) }
        var prototypes: [String: [TitanPrototype]] = [:]
        for c in wBy.keys.sorted() {
            let items = wBy[c]!.map { (w, eg) in
                TitanPrototype(
                    unitEmb: l2Normalize((0..<d).map { w[$0] - wGlobal[$0] }),
                    weightedZ: w,
                    postureEg: eg
                )
            }
            prototypes[c] = kMedoidsPrototypes(items, kMax: kPerClass)
        }
        return TitanPrototypeBundle(
            mu: mu, sd: sd, fw: fw, wGlobal: wGlobal, prototypes: prototypes,
            distLambda: distLambda, gammaPosture: gammaPosture, topK: max(1, topK), limits: [:]
        )
    }

    static func scoreClassifier(
        sample: TitanFeatureVector,
        bundle: TitanPrototypeBundle,
        overlay: TitanPersonalizationOverlay? = nil,
        useCalibratedLimits: Bool = true,
        fallbackMinScore: Double = -10.0,
        fallbackMinMargin: Double = 0.0,
        fallbackMaxZRms: Double = 1e6
    ) -> TitanPrediction {
        let d = bundle.mu.count
        guard d > 0, !bundle.prototypes.isEmpty else {
            return TitanPrediction(acceptedLabel: nil, topLabel: "unknown", score: 0.0, margin: 0.0,
                                   probability: 0.0, zRms: 0.0, rejectedReason: "empty_model")
        }
        guard sample.features.count == d else {
            return TitanPrediction(acceptedLabel: nil, topLabel: "unknown", score: 0.0, margin: 0.0,
                                   probability: 0.0, zRms: 0.0, rejectedReason: "feature_schema_mismatch")
        }
        let w = (0..<d).map { ((sample.features[$0] - bundle.mu[$0]) / max(1e-6, bundle.sd[$0])) * bundle.fw[$0] }
        let e = l2Normalize((0..<d).map { w[$0] - bundle.wGlobal[$0] })
        let eg = sample.postureEg

        var scored: [(String, Double, Double)] = []
        for cls in bundle.prototypes.keys.sorted() {
            var cand = bundle.prototypes[cls] ?? []
            if let ov = overlay { cand.append(contentsOf: ov.prototypesFor(label: cls)) }
            var sims = [Double](); sims.reserveCapacity(cand.count)
            var minD = 1e9
            for p in cand {
                let cosSim = zip(e, p.unitEmb).reduce(0.0) { $0 + $1.0 * $1.1 }
                var zSq = 0.0
                for j in 0..<d { let diff = w[j] - p.weightedZ[j]; zSq += diff * diff }
                let zRms = (zSq / Double(d)).squareRoot()
                if zRms < minD { minD = zRms }
                let pDot = eg.0 * p.postureEg.0 + eg.1 * p.postureEg.1 + eg.2 * p.postureEg.2
                sims.append(cosSim - bundle.distLambda * zRms + bundle.gammaPosture * pDot)
            }
            sims.sort(by: >)
            let kUse = min(bundle.topK, sims.count)
            let topAvg = mean(Array(sims.prefix(kUse)))
            scored.append((cls, topAvg, minD))
        }
        scored.sort { $0.1 > $1.1 }
        let (topCls, topSc, topZ) = scored[0]
        let secondSc = scored.count > 1 ? scored[1].1 : topSc - 1.0
        let margin = topSc - secondSc
        let exps = scored.map { exp(min(30.0, ($0.1 - topSc) * 10.0)) }
        let prob = exps[0] / max(1e-12, exps.reduce(0.0, +))

        let lim = useCalibratedLimits ? bundle.limits[topCls] : nil
        let (minSc, minMar, maxZ): (Double, Double, Double) = {
            if let lim, lim.nCal >= 3 { return (lim.minScore, lim.minMargin, lim.maxZRms) }
            return (fallbackMinScore, fallbackMinMargin, fallbackMaxZRms)
        }()

        var reason: String? = nil
        if useCalibratedLimits && (lim?.nCal ?? 0) < 3 { reason = "uncalibrated_class" }
        else if topSc < minSc { reason = "low_similarity" }
        else if margin < minMar { reason = "low_margin" }
        else if topZ > maxZ { reason = "ood_z_radius" }

        return TitanPrediction(
            acceptedLabel: reason == nil ? topCls : nil,
            topLabel: topCls,
            score: topSc,
            margin: margin,
            probability: prob,
            zRms: topZ,
            rejectedReason: reason
        )
    }

    static func calibrateClassifier(
        bundle: TitanPrototypeBundle,
        calibrationRows: [(String, TitanFeatureVector)],
        oodRows: [TitanFeatureVector] = [],
        scoreQuantile: Double = 0.08,
        marginQuantile: Double = 0.08,
        zQuantile: Double = 0.95
    ) -> TitanPrototypeBundle {
        var correct: [String: [(Double, Double, Double)]] = [:]
        for cls in bundle.prototypes.keys { correct[cls] = [] }
        for (label, fv) in calibrationRows where correct[label] != nil {
            let pred = scoreClassifier(sample: fv, bundle: bundle, useCalibratedLimits: false)
            if pred.topLabel == label {
                correct[label]?.append((pred.score, pred.margin, pred.zRms))
            }
        }
        let oodMaxScore = oodRows.filter { $0.features.count == bundle.mu.count }
            .map { scoreClassifier(sample: $0, bundle: bundle, useCalibratedLimits: false).score }.max() ?? -10.0

        func quant(_ vals: [Double], _ q: Double) -> Double {
            let s = vals.sorted()
            return s[min(s.count - 1, max(0, Int(ceil(Double(s.count) * q)) - 1))]
        }

        var limits: [String: TitanClassLimits] = [:]
        for (cls, rows) in correct where rows.count >= 3 {
            let minSc = max(oodMaxScore + 1e-4, quant(rows.map(\.0), scoreQuantile))
            let minMar = max(0.0, quant(rows.map(\.1), marginQuantile))
            let maxZ = max(0.5, quant(rows.map(\.2), zQuantile))
            limits[cls] = TitanClassLimits(nCal: rows.count, minScore: minSc, minMargin: minMar, maxZRms: maxZ)
        }
        return TitanPrototypeBundle(
            mu: bundle.mu, sd: bundle.sd, fw: bundle.fw, wGlobal: bundle.wGlobal,
            prototypes: bundle.prototypes, distLambda: bundle.distLambda,
            gammaPosture: bundle.gammaPosture, topK: bundle.topK, limits: limits
        )
    }
}

/// Bounded, reversible local personalization overlay fed strictly from user-confirmed sessions.
final class TitanPersonalizationOverlay {
    private let bundle: TitanPrototypeBundle
    private let maxPerClass: Int
    private var byLabel: [String: [TitanPrototype]] = [:]

    init(bundle: TitanPrototypeBundle, maxPerClass: Int = 6) {
        self.bundle = bundle
        self.maxPerClass = max(1, maxPerClass)
    }

    @discardableResult
    func recordConfirmedExample(label: String, sample: TitanFeatureVector, userConfirmed: Bool) -> Bool {
        guard userConfirmed, !label.isEmpty, label != "unknown" else { return false }
        let d = bundle.mu.count
        guard d > 0, sample.features.count == d else { return false }
        let w = (0..<d).map { ((sample.features[$0] - bundle.mu[$0]) / max(1e-6, bundle.sd[$0])) * bundle.fw[$0] }
        let ue = TitanActivityIntelligence.l2Normalize((0..<d).map { w[$0] - bundle.wGlobal[$0] })
        let proto = TitanPrototype(unitEmb: ue, weightedZ: w, postureEg: sample.postureEg)
        var arr = byLabel[label, default: []]
        arr.append(proto)
        if arr.count > maxPerClass { arr.removeFirst() }
        byLabel[label] = arr
        return true
    }

    func prototypesFor(label: String) -> [TitanPrototype] { byLabel[label, default: []] }
    var totalExemplars: Int { byLabel.values.reduce(0) { $0 + $1.count } }
    func resetPersonalization() { byLabel.removeAll() }
}

/// Gap-aware causal 9-state 24h & multisport lifecycle tracker (CP86/87/105 hardened).
final class TitanMultisportStateMachine {
    enum LifecycleState: String, Equatable {
        case stationaryRest = "stationary_rest"
        case ordinaryMovement = "ordinary_movement"
        case candidateWorkout = "candidate_workout"
        case confirmedWorkout = "confirmed_workout"
        case temporaryPause = "temporary_pause"
        case resumedWorkout = "resumed_workout"
        case transitionPending = "transition_pending"
        case endedWorkout = "ended_workout"
        case unknownMovement = "unknown_movement"
    }

    struct MultisportSegment: Equatable {
        let sport: TitanSportSublabel
        let family: TitanActivityFamily
        let startUnix: Int
        let endUnix: Int
        let confirmedUnix: Int?
        let confidence: Double
    }

    private let confirmActiveS: Int
    private let pauseGraceS: Int
    private let maxGapS: Int
    private let transitionConfirmS: Int
    private(set) var state: LifecycleState = .stationaryRest
    private(set) var completed: [MultisportSegment] = []

    private var lastUnix: Int? = nil
    private var startUnix: Int? = nil
    private var confirmedUnix: Int? = nil
    private var lastActiveUnix: Int? = nil
    private var activeS: Int = 0
    private var votes: [TitanSportSublabel: [Double]] = [:]
    private var shiftLabel: TitanSportSublabel? = nil
    private var shiftStart: Int? = nil
    private var shiftS: Int = 0
    private var shiftVotes: [Double] = []

    init(confirmActiveS: Int = 75, pauseGraceS: Int = 90, maxGapS: Int = 90, transitionConfirmS: Int = 90) {
        self.confirmActiveS = max(30, confirmActiveS)
        self.pauseGraceS = max(30, pauseGraceS)
        self.maxGapS = max(30, maxGapS)
        self.transitionConfirmS = max(45, transitionConfirmS)
    }

    private func winningSport(_ v: [TitanSportSublabel: [Double]]) -> (TitanSportSublabel, Double) {
        guard !v.isEmpty else { return (.unknown, 0.0) }
        var bestK: TitanSportSublabel = .unknown
        var bestVals: [Double] = []
        var bestSum = -1.0
        for (k, vals) in v {
            let s = vals.reduce(0.0, +)
            if vals.count > bestVals.count
                || (vals.count == bestVals.count && (s > bestSum || (s == bestSum && k.rawValue > bestK.rawValue))) {
                bestK = k; bestVals = vals; bestSum = s
            }
        }
        return (bestK, bestVals.isEmpty ? 0.0 : bestSum / Double(bestVals.count))
    }

    private func closeCurrent() {
        if let conf = confirmedUnix, let st = startUnix, let en = lastActiveUnix, en > st {
            let (sport, avgConf) = winningSport(votes)
            completed.append(MultisportSegment(
                sport: sport, family: sport.family, startUnix: st, endUnix: en, confirmedUnix: conf, confidence: avgConf
            ))
        }
        startUnix = nil; confirmedUnix = nil; lastActiveUnix = nil; activeS = 0; votes.removeAll()
        shiftLabel = nil; shiftStart = nil; shiftS = 0; shiftVotes.removeAll()
    }

    @discardableResult
    func step(windowStartUnix: Int, windowEndUnix: Int, active: Bool, sport: TitanSportSublabel, confidence: Double) -> LifecycleState {
        let dur = max(1, windowEndUnix - windowStartUnix + 1)
        if let prev = lastUnix, (windowStartUnix - prev - 1) > maxGapS {
            closeCurrent()
            state = .stationaryRest
        }
        lastUnix = windowEndUnix

        if !active {
            if confirmedUnix != nil, let la = lastActiveUnix, (windowEndUnix - la) <= pauseGraceS {
                state = .temporaryPause
            } else {
                let hadConfirmed = confirmedUnix != nil
                closeCurrent()
                state = hadConfirmed ? .endedWorkout : .stationaryRest
            }
            return state
        }

        if startUnix == nil { startUnix = windowStartUnix; activeS = 0 }
        lastActiveUnix = windowEndUnix
        activeS += dur

        if confirmedUnix == nil {
            if sport == .unknown && confidence < 0.35 {
                state = .unknownMovement
            } else {
                votes[sport, default: []].append(confidence)
                if activeS >= confirmActiveS {
                    confirmedUnix = windowEndUnix
                    state = .confirmedWorkout
                } else {
                    state = activeS >= 30 ? .candidateWorkout : .ordinaryMovement
                }
            }
            return state
        }

        state = (state == .temporaryPause) ? .resumedWorkout : .confirmedWorkout
        let (domSport, _) = winningSport(votes)
        if sport != domSport && sport != .unknown {
            if shiftLabel == sport {
                shiftS += dur
                shiftVotes.append(confidence)
                state = .transitionPending
                if shiftS >= transitionConfirmS, let sStart = shiftStart, let st = startUnix {
                    let prevEnd = max(st + 1, sStart - 1)
                    let prevConf = winningSport(votes).1
                    completed.append(MultisportSegment(
                        sport: domSport, family: domSport.family, startUnix: st, endUnix: prevEnd,
                        confirmedUnix: confirmedUnix, confidence: prevConf
                    ))
                    startUnix = sStart
                    confirmedUnix = windowEndUnix
                    votes = [sport: shiftVotes]
                    shiftLabel = nil; shiftStart = nil; shiftS = 0; shiftVotes.removeAll()
                    state = .confirmedWorkout
                }
            } else {
                shiftLabel = sport; shiftStart = windowStartUnix; shiftS = dur; shiftVotes = [confidence]
                state = .transitionPending
            }
        } else {
            shiftLabel = nil; shiftStart = nil; shiftS = 0; shiftVotes.removeAll()
            if sport != .unknown { votes[sport, default: []].append(confidence) }
        }
        return state
    }

    func finalize() -> [MultisportSegment] {
        closeCurrent()
        if !completed.isEmpty { state = .endedWorkout }
        return completed
    }
}

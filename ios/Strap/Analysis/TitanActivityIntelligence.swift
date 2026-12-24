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

struct TitanCandidate: Codable, Equatable {
    let label: String
    let probability: Double
    let score: Double
    let zRms: Double

    enum CodingKeys: String, CodingKey {
        case label
        case probability
        case score
        case zRms = "z_rms"
    }
}

struct TitanPrediction: Equatable {
    let acceptedLabel: String?
    let topLabel: String
    let score: Double
    let margin: Double
    let probability: Double
    let zRms: Double
    let rejectedReason: String?
    var topCandidates: [TitanCandidate] = []
    var allProbabilities: [String: Double] = [:]
}

struct TitanForestLimits: Codable, Equatable {
    let minProb: Double
    let minMargin: Double
    let maxZRms: Double
    let nCal: Int

    enum CodingKeys: String, CodingKey {
        case minProb = "min_prob"
        case minMargin = "min_margin"
        case maxZRms = "max_z_rms"
        case nCal = "n_cal"
    }
}

struct TitanForestModel: Codable {
    let name: String
    let version: String
    let featureDim: Int
    let hasGyro: Bool
    let classes: [String]
    let trees: [[[Double]]]
    let classMeans: [String: [Double]]
    let classInvStds: [String: [Double]]
    let limits: [String: TitanForestLimits]

    enum CodingKeys: String, CodingKey {
        case name, version, classes, trees, limits
        case featureDim = "feature_dim"
        case hasGyro = "has_gyro"
        case classMeans = "class_means"
        case classInvStds = "class_inv_stds"
    }
}

struct TitanV2Bundle: Codable {
    let version: String
    let sha256Manifest: [String: String]
    let cardio6Axis: TitanForestModel?
    let cardioAccel: TitanForestModel?
    let gym6Axis: TitanForestModel?
    let gymAccel: TitanForestModel?

    enum CodingKeys: String, CodingKey {
        case version
        case sha256Manifest = "sha256_manifest"
        case cardio6Axis = "cardio_6axis"
        case cardioAccel = "cardio_accel"
        case gym6Axis = "gym_6axis"
        case gymAccel = "gym_accel"
    }
}

struct TitanRepCountResult: Equatable {
    let count: Int
    let channel: String
    let acf: Double
    let periodS: Double
    let ibiCV: Double
    let dynRMS: Double
    let angROMDeg: Double
    let repTimes: [Double]
    let isPeriodicSet: Bool
}

final class TitanCausalHMMFilter {
    let states: [String]
    private let logStay: Double
    private let logSwitch: Double
    private var logPost: [Double]

    init(states: [String], stayProb: Double = 0.88) {
        self.states = states
        let n = max(1, states.count)
        let off = n > 1 ? (1.0 - stayProb) / Double(n - 1) : 0.0
        self.logStay = log(max(1e-6, stayProb))
        self.logSwitch = n > 1 ? log(max(1e-6, off)) : -30.0
        self.logPost = [Double](repeating: -log(Double(n)), count: n)
    }

    func reset() {
        let n = max(1, states.count)
        logPost = [Double](repeating: -log(Double(n)), count: n)
    }

    func step(_ probsByState: [String: Double]) -> [String: Double] {
        let n = states.count
        guard n > 0 else { return [:] }
        var newLog = [Double](repeating: 0.0, count: n)
        for j in 0..<n {
            var m = -Double.infinity
            var cands = [Double](repeating: 0.0, count: n)
            for i in 0..<n {
                let v = logPost[i] + (i == j ? logStay : logSwitch)
                cands[i] = v
                if v > m { m = v }
            }
            var sumExp = 0.0
            for c in cands { sumExp += exp(c - m) }
            let logPred = m + log(sumExp)
            let obs = max(1e-6, probsByState[states[j]] ?? 1e-6)
            newLog[j] = logPred + log(obs)
        }
        let mx = newLog.max() ?? 0.0
        var exps = newLog.map { exp($0 - mx) }
        let s = max(1e-12, exps.reduce(0.0, +))
        for i in 0..<n {
            exps[i] /= s
            logPost[i] = log(max(1e-12, exps[i]))
        }
        var out: [String: Double] = [:]
        for i in 0..<n { out[states[i]] = exps[i] }
        return out
    }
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
                // Match Python round() for half-sample autocorrelation lags.
                let lag = Int((s * sampleRateHz).rounded(.toNearestOrEven))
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
            rejectedReason: reason,
            topCandidates: scored.prefix(3).enumerated().map { idx, item in
                TitanCandidate(
                    label: item.0,
                    probability: exps[idx] / max(1e-12, exps.reduce(0.0, +)),
                    score: item.1,
                    zRms: item.2
                )
            }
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
    private let transitionConfirmS: Int
    private(set) var state: LifecycleState = .stationaryRest
    private(set) var completed: [MultisportSegment] = []

    private var lastUnix: Int? = nil
    private var startUnix: Int? = nil
    private var confirmedUnix: Int? = nil
    private var lastActiveUnix: Int? = nil
    private var activeS: Int = 0
    private struct Votes {
        var count = 0
        var total = 0.0
        mutating func add(_ value: Double) {
            count += 1
            total += value
        }
    }

    private var votes: [TitanSportSublabel: Votes] = [:]
    private var shiftLabel: TitanSportSublabel? = nil
    private var shiftStart: Int? = nil
    private var shiftS: Int = 0
    private var shiftVotes = Votes()

    init(confirmActiveS: Int = 75, pauseGraceS: Int = 90, maxGapS: Int = 90, transitionConfirmS: Int = 90) {
        self.confirmActiveS = max(30, confirmActiveS)
        self.pauseGraceS = max(30, pauseGraceS)
        // Keep maxGapS for source compatibility. Only observed pauses have grace.
        self.transitionConfirmS = max(45, transitionConfirmS)
    }

    private func winningSport(_ votes: [TitanSportSublabel: Votes]) -> (TitanSportSublabel, Double) {
        let winner = votes.max { a, b in
            (a.value.count, a.value.total, a.key.rawValue) < (b.value.count, b.value.total, b.key.rawValue)
        }
        guard let winner else { return (.unknown, 0.0) }
        return (winner.key, winner.value.total / Double(winner.value.count))
    }

    private func clearShift() {
        shiftLabel = nil
        shiftStart = nil
        shiftS = 0
        shiftVotes = Votes()
    }

    private func closeCurrent() {
        if let conf = confirmedUnix, let st = startUnix, let en = lastActiveUnix, en > st {
            let (sport, avgConf) = winningSport(votes)
            completed.append(MultisportSegment(
                sport: sport, family: sport.family, startUnix: st, endUnix: en, confirmedUnix: conf, confidence: avgConf
            ))
        }
        startUnix = nil; confirmedUnix = nil; lastActiveUnix = nil; activeS = 0; votes.removeAll()
        clearShift()
    }

    @discardableResult
    func step(windowStartUnix: Int, windowEndUnix: Int, active: Bool, sport: TitanSportSublabel,
              confidence: Double, reconnected: Bool = false) -> LifecycleState {
        // Reject before advancing the cursor so a corrected replay can qualify.
        guard !active || (0...1).contains(confidence) else { return state }
        guard windowEndUnix >= windowStartUnix else { return state }
        var start = windowStartUnix
        // The reconnect marker belongs to the window's first second. An
        // overlapping replay can contribute its unseen tail, not its old marker.
        if let prev = lastUnix {
            guard windowEndUnix > prev else { return state }
            if start > prev && (reconnected || start > prev + 1) {
                closeCurrent()
                state = .stationaryRest
            }
            start = max(start, prev + 1)
        }
        let dur = windowEndUnix - start + 1
        lastUnix = windowEndUnix

        if !active {
            clearShift()
            if confirmedUnix != nil, let la = lastActiveUnix, (windowEndUnix - la) <= pauseGraceS {
                state = .temporaryPause
            } else {
                let hadConfirmed = confirmedUnix != nil
                closeCurrent()
                state = hadConfirmed ? .endedWorkout : .stationaryRest
            }
            return state
        }

        if startUnix == nil { startUnix = start; activeS = 0 }
        lastActiveUnix = windowEndUnix
        activeS += dur

        if confirmedUnix == nil {
            if sport == .unknown && confidence < 0.35 {
                state = .unknownMovement
            } else {
                votes[sport, default: Votes()].add(confidence)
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
                shiftVotes.add(confidence)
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
                    clearShift()
                    state = .confirmedWorkout
                }
            } else {
                shiftLabel = sport; shiftStart = start; shiftS = dur; shiftVotes = Votes(count: 1, total: confidence)
                state = .transitionPending
            }
        } else {
            clearShift()
            if sport != .unknown { votes[sport, default: Votes()].add(confidence) }
        }
        return state
    }

    func finalize() -> [MultisportSegment] {
        closeCurrent()
        lastUnix = nil
        if !completed.isEmpty { state = .endedWorkout }
        return completed
    }
}

// MARK: - TITAN V2 Parity Extension (Pure Swift, Zero External Dependencies)

extension TitanActivityIntelligence {
    private static func pyRoundInt(_ x: Double) -> Int {
        Int(x.rounded(.toNearestOrEven))
    }

    private static func medianSorted(_ sortedVals: [Double]) -> Double {
        let m = sortedVals.count
        guard m > 0 else { return 0.0 }
        if m % 2 == 1 { return sortedVals[m / 2] }
        return 0.5 * (sortedVals[m / 2 - 1] + sortedVals[m / 2])
    }

    private static func quantileSorted(_ sortedVals: [Double], _ q: Double) -> Double {
        let n = sortedVals.count
        guard n > 0 else { return 0.0 }
        let pos = max(0.0, min(1.0, q)) * Double(n - 1)
        let lo = Int(floor(pos))
        let hi = min(n - 1, lo + 1)
        let frac = pos - Double(lo)
        return sortedVals[lo] * (1.0 - frac) + sortedVals[hi] * frac
    }

    private static func smoothBoxcar(_ sig: [Double], hz: Double, winS: Double) -> [Double] {
        let n = sig.count
        guard n > 0 else { return [] }
        let w = max(3, pyRoundInt(winS * hz) | 1)
        let pad = w / 2
        var padded = [Double]()
        padded.reserveCapacity(n + 2 * pad)
        for _ in 0..<pad { padded.append(sig[0]) }
        padded.append(contentsOf: sig)
        for _ in 0..<pad { padded.append(sig[n - 1]) }
        var pref = [Double](repeating: 0.0, count: padded.count + 1)
        for i in 0..<padded.count { pref[i + 1] = pref[i] + padded[i] }
        let invW = 1.0 / Double(w)
        var out = [Double](repeating: 0.0, count: n)
        for i in 0..<n { out[i] = (pref[i + w] - pref[i]) * invW }
        return out
    }

    private static func acfPeakPeriod(_ sig: [Double], hz: Double, minS: Double = 0.8, maxS: Double = 4.2) -> (Double, Double) {
        let n = sig.count
        guard n >= 12, hz > 0.0 else { return (0.0, 0.0) }
        let mu = mean(sig)
        let c = sig.map { $0 - mu }
        var e = 0.0
        for v in c { e += v * v }
        guard e > 1e-9 else { return (0.0, 0.0) }
        let lo = max(3, pyRoundInt(minS * hz))
        let hi = min(n - 3, pyRoundInt(maxS * hz))
        guard hi > lo else { return (0.0, 0.0) }
        let step = max(1, pyRoundInt(hz / 25.0))
        var bestR = 0.0
        var bestLag = lo
        var lag = lo
        while lag <= hi {
            var num = 0.0
            for i in lag..<n { num += c[i] * c[i - lag] }
            let r = num / e
            if r > bestR {
                bestR = r
                bestLag = lag
            }
            lag += step
        }
        return (bestR, Double(bestLag) / hz)
    }

    private static func dftSpectralProfile(
        _ sig: [Double],
        hz: Double,
        fMin: Double = 0.2,
        fMax: Double = 6.5
    ) -> (domF: Double, ent: Double, pRow: Double, pWalk: Double, pHi: Double, pCyc: Double, purity: Double) {
        let n = sig.count
        guard n >= 10, hz > 0.0 else { return (0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0) }
        let stride = max(1, Int(hz / 16.0))
        var s: [Double] = []
        let effHz: Double
        if stride > 1 {
            s.reserveCapacity((n + stride - 1) / stride)
            var i = 0
            while i < n {
                s.append(mean(Array(sig[i..<min(n, i + stride)])))
                i += stride
            }
            effHz = hz / Double(stride)
        } else {
            s = sig
            effHz = hz
        }
        let m = s.count
        guard m >= 8 else { return (0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0) }
        let mu = mean(s)
        var c = [Double](repeating: 0.0, count: m)
        for i in 0..<m { c[i] = s[i] - mu }
        let kLo = max(1, Int(ceil(fMin * Double(m) / effHz)))
        let kHi = min(m / 2, Int(floor(min(fMax, effHz * 0.45) * Double(m) / effHz)))
        guard kHi >= kLo else { return (0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0) }

        var freqs: [Double] = []
        var powers: [Double] = []
        let twoPiOverM = 2.0 * Double.pi / Double(m)
        for k in kLo...kHi {
            var re = 0.0
            var im = 0.0
            let w = twoPiOverM * Double(k)
            for i in 0..<m {
                let ang = w * Double(i)
                re += c[i] * cos(ang)
                im -= c[i] * sin(ang)
            }
            freqs.append(Double(k) * effHz / Double(m))
            powers.append(re * re + im * im)
        }
        let tot = powers.reduce(0.0, +)
        guard tot > 1e-12 else { return (0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0) }
        var bestI = 0
        for idx in 1..<powers.count where powers[idx] > powers[bestI] { bestI = idx }
        let domF = freqs[bestI]
        var entSum = 0.0
        for p in powers {
            let pn = p / tot
            entSum += pn * log(pn + 1e-12)
        }
        let ent = -entSum / log(Double(max(2, powers.count)))
        var pRowSum = 0.0
        var pWalkSum = 0.0
        var pHiSum = 0.0
        var pCycSum = 0.0
        for i in 0..<freqs.count {
            let f = freqs[i]
            let p = powers[i]
            if f >= 0.25 && f <= 0.75 { pRowSum += p }
            if f >= 0.80 && f <= 1.95 { pWalkSum += p }
            if f >= 2.20 && f <= 6.50 { pHiSum += p }
            if f >= 0.80 && f <= 1.80 { pCycSum += p }
        }
        return (domF, ent, pRowSum / tot, pWalkSum / tot, pHiSum / tot, pCycSum / tot, powers[bestI] / tot)
    }

    private static func dftSpectralSummary(
        _ sig: [Double],
        hz: Double,
        fMin: Double = 0.2,
        fMax: Double = 6.0
    ) -> (domF: Double, ent: Double, pRow: Double, pCyc: Double, purity: Double) {
        let p = dftSpectralProfile(sig, hz: hz, fMin: fMin, fMax: fMax)
        return (p.domF, p.ent, p.pRow, p.pCyc, p.purity)
    }

    private static func dominantPerpAxis(
        dx: [Double], dy: [Double], dz: [Double],
        eg: (Double, Double, Double)
    ) -> (aPar: [Double], aH1: [Double], linearity: Double) {
        let m = dx.count
        var aPar = [Double](repeating: 0.0, count: m)
        var px = [Double](repeating: 0.0, count: m)
        var py = [Double](repeating: 0.0, count: m)
        var pz = [Double](repeating: 0.0, count: m)
        var totHAcc = 0.0
        for i in 0..<m {
            let ap = dx[i] * eg.0 + dy[i] * eg.1 + dz[i] * eg.2
            aPar[i] = ap
            px[i] = dx[i] - ap * eg.0
            py[i] = dy[i] - ap * eg.1
            pz[i] = dz[i] - ap * eg.2
            totHAcc += px[i] * px[i] + py[i] * py[i] + pz[i] * pz[i]
        }
        let (eh1, lam1) = dominantPCAAxis(dx: px, dy: py, dz: pz)
        let totH = max(1e-8, totHAcc / Double(max(1, m)))
        let lin = min(1.0, lam1 / totH)
        var aH1 = [Double](repeating: 0.0, count: m)
        for i in 0..<m {
            aH1[i] = px[i] * eh1.0 + py[i] * eh1.1 + pz[i] * eh1.2
        }
        return (aPar, aH1, lin)
    }

    static func extractCardioFeaturesV2(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 25.0,
        orientationMode: TitanOrientationMode = .mountInvariant
    ) -> TitanFeatureVector {
        let n = min(ax.count, min(ay.count, az.count))
        let hasG = gxDPS != nil && gyDPS != nil && gzDPS != nil
            && min(gxDPS!.count, min(gyDPS!.count, gzDPS!.count)) >= n
        if n < 12 || sampleRateHz <= 0.0 {
            return TitanFeatureVector(
                features: [Double](repeating: 0.0, count: hasG ? 48 : 33),
                postureEg: (1.0, 0.0, 0.0),
                hasGyro: hasG,
                orientationMode: orientationMode
            )
        }
        let axS = Array(ax.prefix(n)), ayS = Array(ay.prefix(n)), azS = Array(az.prefix(n))
        let mx = mean(axS), my = mean(ayS), mz = mean(azS)
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)
        let egS = [abs(eg.0), abs(eg.1), abs(eg.2)].sorted(by: >)

        var dx = [Double](repeating: 0.0, count: n)
        var dy = [Double](repeating: 0.0, count: n)
        var dz = [Double](repeating: 0.0, count: n)
        var amag = [Double](repeating: 0.0, count: n)
        var araw = [Double](repeating: 0.0, count: n)
        var arawSqSum = 0.0
        var arawMax = 0.0
        for i in 0..<n {
            let dxi = axS[i] - mx
            let dyi = ayS[i] - my
            let dzi = azS[i] - mz
            dx[i] = dxi; dy[i] = dyi; dz[i] = dzi
            amag[i] = (dxi * dxi + dyi * dyi + dzi * dzi).squareRoot()
            let rSq = axS[i] * axS[i] + ayS[i] * ayS[i] + azS[i] * azS[i]
            arawSqSum += rSq
            let rVal = rSq.squareRoot()
            araw[i] = rVal
            if rVal > arawMax { arawMax = rVal }
        }
        let (aPar, aH1, hLin) = dominantPerpAxis(dx: dx, dy: dy, dz: dz, eg: eg)
        var apSqSum = 0.0
        var apFourthSum = 0.0
        var qCnt = 0
        for i in 0..<n {
            let ap2 = aPar[i] * aPar[i]
            apSqSum += ap2
            apFourthSum += ap2 * ap2
            if amag[i] < 0.04 { qCnt += 1 }
        }
        let parRms = (apSqSum / Double(n)).squareRoot()
        // Match Python and the trained bundle: RMS, not mean magnitude.
        let totRms = mean(amag.map { $0 * $0 }).squareRoot()
        let hRms = max(0.0, totRms * totRms - parRms * parRms).squareRoot()
        var jerkAcc = 0.0
        if n > 1 {
            for i in 1..<n {
                let d = amag[i] - amag[i - 1]
                jerkAcc += d * d
            }
            jerkAcc /= Double(n - 1)
        }
        let jerkA = jerkAcc.squareRoot()
        let arawRms = (arawSqSum / Double(n)).squareRoot()
        let crestA = arawMax / max(1e-6, arawRms)

        let win = max(3, pyRoundInt(0.8 * sampleRateHz))
        let bx = smoothBoxcar(axS, hz: sampleRateHz, winS: 0.8)
        let by = smoothBoxcar(ayS, hz: sampleRateHz, winS: 0.8)
        let bz = smoothBoxcar(azS, hz: sampleRateHz, winS: 0.8)
        let half = win / 2
        let loB = min(half, n - 1)
        let hiB = max(loB + 1, n - half)
        var cosT: [Double] = []
        cosT.reserveCapacity(hiB - loB)
        for i in loB..<hiB {
            let bm = max(1e-6, (bx[i] * bx[i] + by[i] * by[i] + bz[i] * bz[i]).squareRoot())
            cosT.append(max(-1.0, min(1.0, (bx[i] * eg.0 + by[i] * eg.1 + bz[i] * eg.2) / bm)))
        }
        cosT.sort()
        let tiltDeg = (acos(quantileSorted(cosT, 0.05)) - acos(quantileSorted(cosT, 0.95))) * 180.0 / Double.pi

        let apS = aPar.sorted()
        let p95 = quantileSorted(apS, 0.95), p05 = quantileSorted(apS, 0.05)
        let aAsym = (p95 - abs(p05)) / max(1e-4, p95 + abs(p05))
        let apVar = max(1e-8, parRms * parRms)
        let aKurt = min(12.0, (apFourthSum / Double(n)) / (apVar * apVar) - 3.0)
        let quietFrac = Double(qCnt) / Double(n)

        let specP = dftSpectralProfile(aPar, hz: sampleRateHz, fMin: 0.2, fMax: 6.5)
        let specM = dftSpectralProfile(amag, hz: sampleRateHz, fMin: 0.2, fMax: 6.5)
        let specH1 = dftSpectralProfile(aH1, hz: sampleRateHz, fMin: 0.2, fMax: 6.5)
        let (stepAcfR, stepAcfPeriod) = acfPeakPeriod(amag, hz: sampleRateHz, minS: 0.45, maxS: 1.25)

        let lagsS = [0.3, 0.5, 0.8, 1.2, 2.0]
        let muAp = mean(aPar)
        var cAp = [Double](repeating: 0.0, count: n)
        var eAp = 0.0
        for i in 0..<n {
            let v = aPar[i] - muAp
            cAp[i] = v
            eAp += v * v
        }
        var acfPar: [Double] = []
        acfPar.reserveCapacity(lagsS.count)
        for s in lagsS {
            let lag = pyRoundInt(s * sampleRateHz)
            if n > lag && lag > 0 && eAp > 1e-9 {
                var num = 0.0
                for i in lag..<n { num += cAp[i] * cAp[i - lag] }
                acfPar.append(num / eAp)
            } else {
                acfPar.append(0.0)
            }
        }

        var featA: [Double] = [
            egS[0], egS[1], egS[2],
            log1p(gm),
            log1p(totRms), log1p(parRms), log1p(hRms), parRms / max(1e-4, totRms),
            log1p(jerkA), crestA,
            tiltDeg / 180.0, hLin, aAsym, aKurt, quietFrac,
            specP.domF, specP.ent, specP.pRow, specP.pWalk, specP.pHi,
            specM.domF, specM.ent, specM.pRow, specM.pWalk, specM.pHi,
        ]
        featA.append(contentsOf: acfPar)
        featA.append(contentsOf: [stepAcfR, stepAcfPeriod, specH1.purity])

        guard hasG, let gx = gxDPS, let gy = gyDPS, let gz = gzDPS else {
            return TitanFeatureVector(features: featA, postureEg: eg, hasGyro: false, orientationMode: orientationMode)
        }
        let gxRaw = Array(gx.prefix(n)), gyRaw = Array(gy.prefix(n)), gzRaw = Array(gz.prefix(n))
        let gmx = mean(gxRaw), gmy = mean(gyRaw), gmz = mean(gzRaw)
        var cgx = [Double](repeating: 0.0, count: n)
        var cgy = [Double](repeating: 0.0, count: n)
        var cgz = [Double](repeating: 0.0, count: n)
        var gPar = [Double](repeating: 0.0, count: n)
        var gmagAC = [Double](repeating: 0.0, count: n)
        var gpSq = 0.0
        var gPerpSq = 0.0
        var gMaxAC = 0.0
        for i in 0..<n {
            let x = gxRaw[i] - gmx
            let y = gyRaw[i] - gmy
            let z = gzRaw[i] - gmz
            cgx[i] = x; cgy[i] = y; cgz[i] = z
            let gp = x * eg.0 + y * eg.1 + z * eg.2
            gPar[i] = gp
            gpSq += gp * gp
            let px = x - gp * eg.0, py = y - gp * eg.1, pz = z - gp * eg.2
            gPerpSq += px * px + py * py + pz * pz
            let gmVal = (x * x + y * y + z * z).squareRoot()
            gmagAC[i] = gmVal
            if gmVal > gMaxAC { gMaxAC = gmVal }
        }
        let gpRms = (gpSq / Double(n)).squareRoot()
        let gPerpRms = (gPerpSq / Double(n)).squareRoot()
        let gTotRms = max(1e-3, (gpRms * gpRms + gPerpRms * gPerpRms).squareRoot())
        var jerkGAcc = 0.0
        if n > 1 {
            for i in 1..<n {
                let d = gmagAC[i] - gmagAC[i - 1]
                jerkGAcc += d * d
            }
            jerkGAcc /= Double(n - 1)
        }
        let jerkG = jerkGAcc.squareRoot()
        let crestG = gTotRms > 0.5 ? (gMaxAC / gTotRms) : 1.0

        let (vg1, _) = dominantPCAAxis(dx: cgx, dy: cgy, dz: cgz)
        let (va1, _) = dominantPCAAxis(dx: dx, dy: dy, dz: dz)
        let vgGrav = abs(vg1.0 * eg.0 + vg1.1 * eg.1 + vg1.2 * eg.2)
        let vgVa = abs(vg1.0 * va1.0 + vg1.1 * va1.1 + vg1.2 * va1.2)

        let gpS = gPar.sorted()
        let gp95 = quantileSorted(gpS, 0.95), gp05 = quantileSorted(gpS, 0.05)
        let gAsym = (gp95 - abs(gp05)) / max(1.0, gp95 + abs(gp05))
        let aDynRms = max(0.03, totRms)
        let gARatio = min(10.0, gTotRms / (100.0 * aDynRms))

        let blk = max(1, pyRoundInt(sampleRateHz))
        let nb = n / blk
        var gCv = 0.0
        if nb >= 3 {
            var g1s: [Double] = []
            g1s.reserveCapacity(nb)
            for b in 0..<nb {
                var acc = 0.0
                for j in 0..<blk {
                    let v = gmagAC[b * blk + j]
                    acc += v * v
                }
                g1s.append((acc / Double(blk)).squareRoot())
            }
            let mg1 = mean(g1s)
            gCv = pvariance(g1s).squareRoot() / max(1.0, mg1)
        }

        let specG = dftSpectralProfile(gmagAC, hz: sampleRateHz, fMin: 0.2, fMax: 6.5)
        let (stepAcfG, _) = acfPeakPeriod(gmagAC, hz: sampleRateHz, minS: 0.45, maxS: 1.25)

        let featG: [Double] = [
            log1p(gTotRms),
            gpRms / gTotRms,
            gPerpRms / gTotRms,
            log1p(jerkG),
            crestG,
            vgGrav,
            vgVa,
            gAsym,
            gARatio,
            gCv,
            specG.domF,
            specG.pRow,
            specG.pWalk,
            specG.pHi,
            stepAcfG,
        ]
        return TitanFeatureVector(features: featA + featG, postureEg: eg, hasGyro: true, orientationMode: orientationMode)
    }

    static func extractGymFeaturesV2(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0,
        orientationMode: TitanOrientationMode = .wristStandard
    ) -> TitanFeatureVector {
        let v1 = extractGymFeatures(ax: ax, ay: ay, az: az, gxDps: gxDPS, gyDps: gyDPS, gzDps: gzDPS, sampleRateHz: sampleRateHz, orientationMode: orientationMode)
        let n = min(ax.count, min(ay.count, az.count))
        let hasG = v1.hasGyro
        if n < 12 || sampleRateHz <= 0.0 {
            return TitanFeatureVector(features: v1.features + [Double](repeating: 0.0, count: hasG ? 18 : 8), postureEg: v1.postureEg, hasGyro: hasG, orientationMode: orientationMode)
        }
        let trim = n >= 120 ? Int(0.10 * Double(n)) : 0
        let s0 = trim, s1 = n - trim
        let m = max(1, s1 - s0)
        if m < 10 {
            return TitanFeatureVector(features: v1.features + [Double](repeating: 0.0, count: hasG ? 18 : 8), postureEg: v1.postureEg, hasGyro: hasG, orientationMode: orientationMode)
        }
        let axc = Array(ax[s0..<s1]), ayc = Array(ay[s0..<s1]), azc = Array(az[s0..<s1])
        let mx = mean(axc), my = mean(ayc), mz = mean(azc)
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)
        var dx = [Double](repeating: 0.0, count: m)
        var dy = [Double](repeating: 0.0, count: m)
        var dz = [Double](repeating: 0.0, count: m)
        for i in 0..<m {
            dx[i] = axc[i] - mx
            dy[i] = ayc[i] - my
            dz[i] = azc[i] - mz
        }
        let (aPar, aH1, hLin) = dominantPerpAxis(dx: dx, dy: dy, dz: dz, eg: eg)
        var apSq = 0.0, apCube = 0.0, h1Sq = 0.0
        for i in 0..<m {
            let ap = aPar[i]
            apSq += ap * ap
            apCube += ap * ap * ap
            h1Sq += aH1[i] * aH1[i]
        }
        let vParRms = max(1e-6, (apSq / Double(m)).squareRoot())
        let h1Rms = (h1Sq / Double(m)).squareRoot()
        let vhRatio = min(4.0, vParRms / max(1e-4, h1Rms))
        let (acfPar, fPar) = acfPeakPeriod(aPar, hz: sampleRateHz, minS: 0.7, maxS: 4.2)
        let (acfH1, fH1) = acfPeakPeriod(aH1, hz: sampleRateHz, minS: 0.7, maxS: 4.2)
        let signedEgZ = orientationMode == .mountInvariant ? abs(eg.2) : eg.2
        let aParSkew = max(-4.0, min(4.0, (apCube / Double(m)) / max(1e-8, pow(vParRms, 3))))
        let extraA = [hLin, vhRatio, acfPar, fPar, acfH1, fH1, signedEgZ, aParSkew]

        guard hasG, let gx = gxDPS, let gy = gyDPS, let gz = gzDPS else {
            return TitanFeatureVector(features: v1.features + extraA, postureEg: eg, hasGyro: false, orientationMode: orientationMode)
        }
        let gxc = Array(gx[s0..<s1]), gyc = Array(gy[s0..<s1]), gzc = Array(gz[s0..<s1])
        var px = [Double](repeating: 0.0, count: m)
        var py = [Double](repeating: 0.0, count: m)
        var pz = [Double](repeating: 0.0, count: m)
        for i in 0..<m {
            px[i] = dx[i] - aPar[i] * eg.0
            py[i] = dy[i] - aPar[i] * eg.1
            pz[i] = dz[i] - aPar[i] * eg.2
        }
        let (eh1, _) = dominantPCAAxis(dx: px, dy: py, dz: pz)
        let eh2 = (
            eg.1 * eh1.2 - eg.2 * eh1.1,
            eg.2 * eh1.0 - eg.0 * eh1.2,
            eg.0 * eh1.1 - eg.1 * eh1.0
        )
        var gPar = [Double](repeating: 0.0, count: m)
        var gH1Sq = 0.0, gH2Sq = 0.0, gParSq = 0.0, gTotSq = 0.0
        for i in 0..<m {
            let x = gxc[i], y = gyc[i], z = gzc[i]
            let gp = x * eg.0 + y * eg.1 + z * eg.2
            let gh1 = x * eh1.0 + y * eh1.1 + z * eh1.2
            let gh2 = x * eh2.0 + y * eh2.1 + z * eh2.2
            gPar[i] = gp
            gParSq += gp * gp
            gH1Sq += gh1 * gh1
            gH2Sq += gh2 * gh2
            gTotSq += x * x + y * y + z * z
        }
        let gTot = max(1e-2, (gTotSq / Double(m)).squareRoot())
        let gParFrac = (gParSq / Double(m)).squareRoot() / gTot
        let gH1Frac = (gH1Sq / Double(m)).squareRoot() / gTot
        let gH2Frac = (gH2Sq / Double(m)).squareRoot() / gTot

        let (vg1, lamG) = dominantPCAAxis(dx: gxc, dy: gyc, dz: gzc)
        var gDom = [Double](repeating: 0.0, count: m)
        for i in 0..<m {
            gDom[i] = gxc[i] * vg1.0 + gyc[i] * vg1.1 + gzc[i] * vg1.2
        }
        let (acfG, fG) = acfPeakPeriod(gDom, hz: sampleRateHz, minS: 0.7, maxS: 4.2)
        let gLin = min(1.0, lamG / (gTot * gTot))

        let rho = exp(-1.0 / (1.8 * sampleRateHz))
        let dt = 1.0 / sampleRateHz
        var val = 0.0
        var ang: [Double] = []
        ang.reserveCapacity(m)
        for gd in gDom {
            val = rho * val + gd * dt
            ang.append(val)
        }
        let angS = ang.sorted()
        let angRom = (quantileSorted(angS, 0.95) - quantileSorted(angS, 0.05)) / 180.0
        var crossAcc = 0.0
        for i in 0..<m {
            let pxG = gxc[i] - gPar[i] * eg.0
            let pyG = gyc[i] - gPar[i] * eg.1
            let pzG = gzc[i] - gPar[i] * eg.2
            crossAcc += abs(aPar[i]) * (pxG * pxG + pyG * pyG + pzG * pzG).squareRoot()
        }
        let aGCross = (crossAcc / Double(m)) / (max(1e-4, vParRms) * gTot)
        let gdS = gDom.sorted()
        let gp95 = quantileSorted(gdS, 0.95), gp05 = quantileSorted(gdS, 0.05)
        let gAsym = (gp95 - abs(gp05)) / max(1.0, gp95 + abs(gp05))
        let (_, _, _, _, gPurity) = dftSpectralSummary(gDom, hz: sampleRateHz, fMin: 0.2, fMax: 5.0)

        let extraG = [gParFrac, gH1Frac, gH2Frac, acfG, fG, gLin, min(2.0, angRom), min(2.0, aGCross), gAsym, gPurity]
        return TitanFeatureVector(features: v1.features + extraA + extraG, postureEg: eg, hasGyro: true, orientationMode: orientationMode)
    }

    private static func mahalanobisZRms(_ features: [Double], _ meanVec: [Double], _ invStd: [Double]) -> Double {
        let d = features.count
        guard d > 0, meanVec.count == d, invStd.count == d else { return 0.0 }
        var acc = 0.0
        for i in 0..<d {
            let z = min(6.0, abs(features[i] - meanVec[i]) * invStd[i])
            acc += z * z
        }
        return (acc / Double(d)).squareRoot()
    }

    static func scoreForestV2(
        sample: TitanFeatureVector,
        model: TitanForestModel,
        personalizationBias: [String: Double]? = nil,
        useCalibratedLimits: Bool = true
    ) -> TitanPrediction {
        guard !model.trees.isEmpty, !model.classes.isEmpty else {
            return TitanPrediction(acceptedLabel: nil, topLabel: "unknown", score: 0.0, margin: 0.0, probability: 0.0, zRms: 0.0, rejectedReason: "empty_model")
        }
        guard sample.features.count == model.featureDim else {
            return TitanPrediction(acceptedLabel: nil, topLabel: "unknown", score: 0.0, margin: 0.0, probability: 0.0, zRms: 0.0, rejectedReason: "feature_schema_mismatch")
        }
        if sample.features.contains(where: { !$0.isFinite }) {
            return TitanPrediction(acceptedLabel: nil, topLabel: "unknown", score: 0.0, margin: 0.0, probability: 0.0, zRms: 0.0, rejectedReason: "non_finite_features")
        }

        let nc = model.classes.count
        var sums = [Double](repeating: 0.0, count: nc)
        let invNt = 1.0 / Double(model.trees.count)
        let feats = sample.features
        for tree in model.trees {
            var idx = 0
            while true {
                let node = tree[idx]
                if node.count == nc {
                    for cI in 0..<nc { sums[cI] += node[cI] * 0.001 }
                    break
                }
                let fIdx = Int(node[0])
                idx = feats[fIdx] <= node[1] ? Int(node[2]) : Int(node[3])
            }
        }
        var probs = sums.map { $0 * invNt }
        if let bias = personalizationBias {
            var nudged = [Double](repeating: 0.0, count: nc)
            for i in 0..<nc {
                let d = max(-0.08, min(0.10, bias[model.classes[i]] ?? 0.0))
                nudged[i] = max(0.0, probs[i] + d)
            }
            let pt = nudged.reduce(0.0, +)
            if pt > 1e-9 { probs = nudged.map { $0 / pt } }
        }

        var zByCls: [String: Double] = [:]
        for clsI in model.classes {
            if let mu = model.classMeans[clsI], let istd = model.classInvStds[clsI] {
                zByCls[clsI] = mahalanobisZRms(feats, mu, istd)
            }
        }
        let ranked = (0..<nc)
            .map { i in (model.classes[i], probs[i], zByCls[model.classes[i]] ?? 0.0) }
            .sorted { $0.1 > $1.1 }
        let (topCls, topP, topZ) = ranked[0]
        let secondP = ranked.count > 1 ? ranked[1].1 : 0.0
        let margin = topP - secondP
        let lim = useCalibratedLimits ? model.limits[topCls] : nil
        var reason: String? = nil
        if let lim {
            if topP < lim.minProb { reason = "low_probability" }
            else if margin < lim.minMargin { reason = "low_margin" }
            else if topZ > lim.maxZRms { reason = "ood_z_radius" }
        }
        var probMap: [String: Double] = [:]
        for i in 0..<nc { probMap[model.classes[i]] = probs[i] }
        return TitanPrediction(
            acceptedLabel: reason == nil ? topCls : nil,
            topLabel: topCls,
            score: topP,
            margin: margin,
            probability: topP,
            zRms: topZ,
            rejectedReason: reason,
            topCandidates: ranked.prefix(3).map { TitanCandidate(label: $0.0, probability: $0.1, score: $0.1, zRms: $0.2) },
            allProbabilities: probMap
        )
    }

    static func assessR21WindowQualityV2(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        accelRailSamples: Int = 0,
        gyroRailSamples: Int = 0
    ) -> (ok: Bool, reason: String?, dynRMS: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 12 else { return (false, "insufficient_samples", 0.0) }
        for i in 0..<n where !ax[i].isFinite || !ay[i].isFinite || !az[i].isFinite {
            return (false, "non_finite_accel", 0.0)
        }
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS, min(gx.count, min(gy.count, gz.count)) >= n {
            for i in 0..<n where !gx[i].isFinite || !gy[i].isFinite || !gz[i].isFinite {
                return (false, "non_finite_gyro", 0.0)
            }
        }
        if Double(accelRailSamples) / Double(n) > 0.02 || Double(gyroRailSamples) / Double(n) > 0.02 {
            return (false, "sensor_rail_saturated", 0.0)
        }
        let axS = Array(ax.prefix(n)), ayS = Array(ay.prefix(n)), azS = Array(az.prefix(n))
        let mx = mean(axS), my = mean(ayS), mz = mean(azS)
        let gm = (mx * mx + my * my + mz * mz).squareRoot()
        guard (0.55...1.45).contains(gm) else { return (false, "gravity_implausible", 0.0) }
        let dynRMS = mean((0..<n).map { (axS[$0] - mx) * (axS[$0] - mx) + (ayS[$0] - my) * (ayS[$0] - my) + (azS[$0] - mz) * (azS[$0] - mz) }).squareRoot()
        return (true, nil, dynRMS)
    }

    private static func findPeaks1D(_ sig: [Double], minDist: Int, minProm: Double) -> [(Int, Double)] {
        let n = sig.count
        guard n >= 3 else { return [] }
        var rawIdx: [Int] = []
        for i in 1..<(n - 1) where sig[i] >= sig[i - 1] && sig[i] > sig[i + 1] { rawIdx.append(i) }
        guard !rawIdx.isEmpty else { return [] }
        var promOK: [(Int, Double)] = []
        for p in rawIdx {
            let pk = sig[p]
            var leftMin = pk
            if p > 0 {
                for j in stride(from: p - 1, through: 0, by: -1) {
                    if sig[j] < leftMin { leftMin = sig[j] }
                    if sig[j] > pk { break }
                }
            }
            var rightMin = pk
            if p + 1 < n {
                for j in (p + 1)..<n {
                    if sig[j] < rightMin { rightMin = sig[j] }
                    if sig[j] > pk { break }
                }
            }
            let prom = pk - max(leftMin, rightMin)
            if prom >= minProm { promOK.append((p, prom)) }
        }
        var selected: [(Int, Double)] = []
        for (idx, prom) in promOK.sorted(by: { sig[$0.0] > sig[$1.0] }) {
            if selected.allSatisfy({ abs(idx - $0.0) >= minDist }) {
                selected.append((idx, prom))
            }
        }
        selected.sort { $0.0 < $1.0 }
        return selected
    }

    static func countRepsPhysicsV2(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        hz: Double = 50.0,
        exerciseHint: String? = nil
    ) -> TitanRepCountResult {
        var n = min(ax.count, min(ay.count, az.count))
        var effHz = hz
        guard effHz > 0.0, n >= Int(1.5 * effHz) else {
            return TitanRepCountResult(count: 0, channel: "none", acf: 0.0, periodS: 0.0, ibiCV: 1.0, dynRMS: 0.0, angROMDeg: 0.0, repTimes: [], isPeriodicSet: false)
        }
        var axS = Array(ax.prefix(n)), ayS = Array(ay.prefix(n)), azS = Array(az.prefix(n))
        var gxS = (gxDPS != nil && gyDPS != nil && gzDPS != nil && min(gxDPS!.count, min(gyDPS!.count, gzDPS!.count)) >= n) ? Array(gxDPS!.prefix(n)) : nil
        var gyS = gxS != nil ? Array(gyDPS!.prefix(n)) : nil
        var gzS = gxS != nil ? Array(gzDPS!.prefix(n)) : nil

        if effHz > 60.0 {
            let step = max(2, pyRoundInt(effHz / 50.0))
            let mDec = n / step
            if mDec >= Int(1.5 * (effHz / Double(step))) {
                axS = (0..<mDec).map { mean(Array(axS[($0 * step)..<(($0 + 1) * step)])) }
                ayS = (0..<mDec).map { mean(Array(ayS[($0 * step)..<(($0 + 1) * step)])) }
                azS = (0..<mDec).map { mean(Array(azS[($0 * step)..<(($0 + 1) * step)])) }
                if let gxv = gxS, let gyv = gyS, let gzv = gzS {
                    gxS = (0..<mDec).map { mean(Array(gxv[($0 * step)..<(($0 + 1) * step)])) }
                    gyS = (0..<mDec).map { mean(Array(gyv[($0 * step)..<(($0 + 1) * step)])) }
                    gzS = (0..<mDec).map { mean(Array(gzv[($0 * step)..<(($0 + 1) * step)])) }
                }
                n = mDec
                effHz = effHz / Double(step)
            }
        }

        let mx = mean(axS), my = mean(ayS), mz = mean(azS)
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)
        let dx = axS.map { $0 - mx }, dy = ayS.map { $0 - my }, dz = azS.map { $0 - mz }
        var dynSq = 0.0
        for i in 0..<n { dynSq += dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i] }
        let dynRMS = (dynSq / Double(n)).squareRoot()
        let aPar = (0..<n).map { dx[$0] * eg.0 + dy[$0] * eg.1 + dz[$0] * eg.2 }

        let rhoV = exp(-1.0 / (0.85 * effHz))
        let dt = 1.0 / effHz
        var vp = 0.0
        var vParRaw: [Double] = []
        vParRaw.reserveCapacity(n)
        for ap in aPar {
            vp = rhoV * vp + ap * dt
            vParRaw.append(vp)
        }
        let vDrift = smoothBoxcar(vParRaw, hz: effHz, winS: 4.5)
        let vPar = (0..<n).map { vParRaw[$0] - vDrift[$0] }

        let varsA = [mean(dx.map { $0 * $0 }), mean(dy.map { $0 * $0 }), mean(dz.map { $0 * $0 })]
        let domAxisIdx = varsA.enumerated().max(by: { $0.1 < $1.1 })?.offset ?? 0
        let domSeq = domAxisIdx == 0 ? axS : (domAxisIdx == 1 ? ayS : azS)

        var candidates: [String: ([Double], Double)] = [
            "a_par": (smoothBoxcar(aPar, hz: effHz, winS: 0.22), 0.06),
            "v_par": (smoothBoxcar(vPar, hz: effHz, winS: 0.22), 0.012),
            "a_dom": (smoothBoxcar(domSeq, hz: effHz, winS: 0.24), 0.06),
        ]
        var angRom = 0.0
        var cgx: [Double]? = nil, cgy: [Double]? = nil, cgz: [Double]? = nil
        if let gxv = gxS, let gyv = gyS, let gzv = gzS {
            let gmx = mean(gxv), gmy = mean(gyv), gmz = mean(gzv)
            var gxC = [Double](repeating: 0.0, count: n)
            var gyC = [Double](repeating: 0.0, count: n)
            var gzC = [Double](repeating: 0.0, count: n)
            for i in 0..<n {
                gxC[i] = gxv[i] - gmx
                gyC[i] = gyv[i] - gmy
                gzC[i] = gzv[i] - gmz
            }
            cgx = gxC; cgy = gyC; cgz = gzC
            let (vg1, _) = dominantPCAAxis(dx: gxC, dy: gyC, dz: gzC)
            var gDom = [Double](repeating: 0.0, count: n)
            for i in 0..<n {
                gDom[i] = gxC[i] * vg1.0 + gyC[i] * vg1.1 + gzC[i] * vg1.2
            }
            let rhoG = exp(-1.0 / (2.0 * effHz))
            var th = 0.0
            var thRaw: [Double] = []
            thRaw.reserveCapacity(n)
            for gd in gDom {
                th = rhoG * th + gd * dt
                thRaw.append(th)
            }
            let thDrift = smoothBoxcar(thRaw, hz: effHz, winS: 5.0)
            let thetaS = smoothBoxcar((0..<n).map { thRaw[$0] - thDrift[$0] }, hz: effHz, winS: 0.20)
            let thSorted = thetaS.sorted()
            angRom = quantileSorted(thSorted, 0.95) - quantileSorted(thSorted, 0.05)
            candidates["theta_g"] = (thetaS, 10.0)
        }

        var bestName = "v_par"
        var bestScore = -1e9
        var bestACF = 0.0
        var bestPeriod = 2.0
        let hint = (exerciseHint ?? "").lowercased()
        for (cname, pair) in candidates {
            let (sig, minRom) = pair
            let ss = sig.sorted()
            let span = quantileSorted(ss, 0.95) - quantileSorted(ss, 0.05)
            if span < minRom { continue }
            let (acfR, perS) = acfPeakPeriod(sig, hz: effHz, minS: 0.8, maxS: 4.2)
            var bonus = 0.0
            if ["bicep_curls", "bicep_curl", "tricep_extensions", "tricep_extension", "lateral_shoulder_raises", "lateral_raise"].contains(hint) && cname == "theta_g" {
                bonus = 0.12
            } else if ["dumbbell_shoulder_press", "shoulder_press", "chest_press", "bench_press", "push_press", "bb_military_press"].contains(hint) && cname == "v_par" {
                bonus = 0.12
            } else if ["squats", "squat", "lunges", "lunge", "pushups", "push_up", "situps"].contains(hint) && (cname == "v_par" || cname == "a_par") {
                bonus = 0.08
            }
            if acfR + bonus > bestScore {
                bestScore = acfR + bonus
                bestACF = acfR
                bestName = cname
                bestPeriod = perS > 0.0 ? perS : 2.0
            }
        }

        let (sig, minRom) = candidates[bestName]!
        let ss = sig.sorted()
        let span = quantileSorted(ss, 0.95) - quantileSorted(ss, 0.05)
        if span < minRom {
            return TitanRepCountResult(count: 0, channel: bestName, acf: (bestACF * 1000).rounded() / 1000, periodS: bestPeriod, ibiCV: 1.0, dynRMS: dynRMS, angROMDeg: angRom, repTimes: [], isPeriodicSet: false)
        }
        let md = min(pyRoundInt(1.6 * effHz), max(pyRoundInt(0.65 * effHz), pyRoundInt(0.58 * bestPeriod * effHz)))
        let prom = max(0.30 * span, minRom * 0.65)
        let pp = findPeaks1D(sig, minDist: md, minProm: prom)
        let pn = findPeaks1D(sig.map { -$0 }, minDist: md, minProm: prom)
        let p95 = quantileSorted(ss, 0.95), p50 = quantileSorted(ss, 0.50), p05 = quantileSorted(ss, 0.05)
        var peaks: [(Int, Double)]
        if pp.count >= 2 && pn.count >= 2 && abs(pp.count - pn.count) == 1 {
            peaks = pp.count > pn.count ? pp : pn
        } else {
            peaks = (p95 - p50) >= (p50 - p05) ? pp : pn
        }
        if peaks.count >= 3 {
            let sortedP = peaks.map(\.1).sorted()
            let ref = medianSorted(Array(sortedP[(sortedP.count / 2)...]))
            let floorP = max(minRom * 0.55, 0.42 * ref)
            peaks = peaks.filter { $0.1 >= floorP }
        }
        let repTimes = peaks.map { ((Double($0.0) / effHz) * 1000).rounded() / 1000 }
        var cnt = repTimes.count
        if (hint == "bicep_curl" || hint == "bicep_curls"), bestPeriod > 2.9, let gxv = cgx, let gyv = cgy, let gzv = cgz {
            var actCnt = 0
            for i in 0..<n where (gxv[i] * gxv[i] + gyv[i] * gyv[i] + gzv[i] * gzv[i]).squareRoot() > 35.0 { actCnt += 1 }
            if Double(actCnt) / Double(n) < 0.75 { cnt *= 2 }
        }
        var ibiCV = 1.0
        if repTimes.count >= 3 {
            let ibis = (1..<repTimes.count).map { repTimes[$0] - repTimes[$0 - 1] }
            let mIbi = mean(ibis)
            if mIbi > 1e-6 { ibiCV = pvariance(ibis).squareRoot() / mIbi }
        }
        let isPeriodic = cnt >= 4 && bestACF >= 0.45 && ibiCV <= 0.35 && (dynRMS >= 0.14 || angRom >= 28.0)
        return TitanRepCountResult(
            count: cnt,
            channel: bestName,
            acf: (bestACF * 1000).rounded() / 1000,
            periodS: (bestPeriod * 100).rounded() / 100,
            ibiCV: (ibiCV * 1000).rounded() / 1000,
            dynRMS: (dynRMS * 10000).rounded() / 10000,
            angROMDeg: (angRom * 10).rounded() / 10,
            repTimes: repTimes,
            isPeriodicSet: isPeriodic
        )
    }
}

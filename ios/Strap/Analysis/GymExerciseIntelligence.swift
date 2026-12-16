import Foundation

/// Causal gym exercise recognition, repetition counting, and set/rest segmentation
/// over R21 100 Hz 6-DOF IMU (or R22 Tag-6 25 Hz 3-axis fallback).
enum GymExerciseIntelligence {
    enum ExerciseKind: String, Codable, Equatable, CaseIterable {
        case shoulderPress = "shoulder_press"
        case chestPress = "chest_press"
        case benchPress = "bench_press"
        case squat = "squat"
        case bicepCurl = "bicep_curl"
        case unknown
    }

    struct ExerciseSetSegment: Codable, Equatable {
        let startUnix: Double
        let endUnix: Double
        let exercise: ExerciseKind
        let repCount: Int
        let confidence: Double
        let source: String
    }

    struct RestSegment: Codable, Equatable {
        let startUnix: Double
        let endUnix: Double
        let durationSeconds: Double
    }

    struct Summary: Codable, Equatable {
        let sets: [ExerciseSetSegment]
        let rests: [RestSegment]
        let totalReps: Int
    }

    private static let prototypes: [ExerciseKind: [Double]] = [
        .shoulderPress: [0.16, 0.90, 0.25, 0.02, 0.96, 0.02, 0.16],
        .chestPress:    [0.25, 0.85, 0.35, 0.02, 0.02, 0.96, 0.16],
        .benchPress:    [0.16, 0.22, 0.92, 0.02, 0.02, 0.96, 0.15],
        .squat:         [0.20, 0.92, 0.20, 0.02, 0.90, 0.08, 0.06],
        .bicepCurl:     [0.18, 0.55, 0.72, 0.02, 0.49, 0.49, 0.92]
    ]

    private static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        var dot = 0.0, na = 0.0, nb = 0.0
        for (x, y) in zip(a, b) {
            dot += x * y
            na += x * x
            nb += y * y
        }
        let denom = na.squareRoot() * nb.squareRoot()
        return denom > 1e-9 ? dot / denom : 0.0
    }

    static func classifyWindow(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        minDynamicG: Double = 0.06
    ) -> (exercise: ExerciseKind, confidence: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 20 else { return (.unknown, 0) }
        let mx = Stats.mean(Array(ax.prefix(n)))
        let my = Stats.mean(Array(ay.prefix(n)))
        let mz = Stats.mean(Array(az.prefix(n)))
        let vx = Stats.mean((0..<n).map { (ax[$0] - mx) * (ax[$0] - mx) })
        let vy = Stats.mean((0..<n).map { (ay[$0] - my) * (ay[$0] - my) })
        let vz = Stats.mean((0..<n).map { (az[$0] - mz) * (az[$0] - mz) })
        let vtot = vx + vy + vz
        guard vtot.squareRoot() >= minDynamicG else { return (.unknown, 0) }

        var gnorm = 0.0
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            let m = min(n, min(gx.count, min(gy.count, gz.count)))
            if m > 0 {
                let grms = Stats.mean((0..<m).map { gx[$0]*gx[$0] + gy[$0]*gy[$0] + gz[$0]*gz[$0] }).squareRoot()
                gnorm = min(1.0, grms / 140.0)
            }
        }
        let vec = [min(1.0, abs(mx)), min(1.0, abs(my)), min(1.0, abs(mz)), vx / vtot, vy / vtot, vz / vtot, gnorm]
        let scored = prototypes.map { ($0.key, cosine(vec, $0.value)) }.sorted { $0.1 > $1.1 }
        var best = scored[0]
        if (best.0 == .shoulderPress || best.0 == .squat), vy >= 0.45 * vtot {
            let ySlice = ay.prefix(n)
            let p2p = (ySlice.max() ?? 0) - (ySlice.min() ?? 0)
            best.0 = (p2p >= 0.85 || gnorm >= 0.12) ? .shoulderPress : .squat
        } else if (best.0 == .chestPress || best.0 == .benchPress), vz >= 0.45 * vtot {
            best.0 = abs(my) > abs(mz) ? .chestPress : .benchPress
        }
        if best.1 < 0.72 { return (.unknown, best.1) }
        return (best.0, min(0.99, best.1))
    }

    static func countRepsCausal(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= max(10, Int(sampleRateHz)) else { return [] }
        let mx = Stats.mean(Array(ax.prefix(n)))
        let my = Stats.mean(Array(ay.prefix(n)))
        let mz = Stats.mean(Array(az.prefix(n)))
        let vars = [
            Stats.mean((0..<n).map { (ax[$0] - mx) * (ax[$0] - mx) }),
            Stats.mean((0..<n).map { (ay[$0] - my) * (ay[$0] - my) }),
            Stats.mean((0..<n).map { (az[$0] - mz) * (az[$0] - mz) })
        ]
        let domIdx = vars.firstIndex(of: vars.max() ?? 0) ?? 1
        var raw = Array([ax, ay, az][domIdx].prefix(n))
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            let m = min(n, min(gx.count, min(gy.count, gz.count)))
            if m > 0 {
                let gxRMS = Stats.mean((0..<m).map { gx[$0] * gx[$0] }).squareRoot()
                if gxRMS > 45.0 && (vars.max() ?? 0) < 0.08 {
                    raw = gx.prefix(m).map { $0 / 250.0 }
                }
            }
        }
        let win = max(3, Int((0.25 * sampleRateHz).rounded()))
        var smooth = [Double](repeating: 0, count: raw.count)
        for i in 0..<raw.count {
            let lo = max(0, i - win + 1)
            smooth[i] = Stats.mean(Array(raw[lo...i]))
        }
        let minGap = max(2, Int((minPeriodS * sampleRateHz).rounded()))
        var reps: [Double] = []
        var lookingForPeak = true
        var curMin = smooth[0]
        var curMax = smooth[0]
        var lastRep = -minGap
        for i in 1..<smooth.count {
            let v = smooth[i]
            if lookingForPeak {
                if v > curMax { curMax = v }
                if v < curMin { curMin = v }
                if curMax - curMin >= minProminence && curMax - v >= minProminence * 0.45 {
                    if i - lastRep >= minGap {
                        reps.append(Double(i) / sampleRateHz)
                        lastRep = i
                        lookingForPeak = false
                        curMin = v
                    }
                }
            } else {
                if v < curMin { curMin = v }
                if v > curMax { curMax = v }
                if v - curMin >= minProminence * 0.45 {
                    lookingForPeak = true
                    curMax = v
                }
            }
        }
        if lookingForPeak, (curMax - curMin) >= minProminence, (smooth.count - 1 - lastRep) >= minGap {
            reps.append(Double(smooth.count - 1) / sampleRateHz)
        }
        return reps
    }

    static func analyzeSession(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        startUnix: Double = 0.0,
        maxInterRepS: Double = 6.0,
        minRepsPerSet: Int = 3,
        source: String = "r21_primary_100hz"
    ) -> Summary {
        let reps = countRepsCausal(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        guard reps.count >= minRepsPerSet else { return Summary(sets: [], rests: [], totalReps: 0) }
        var clusters: [[Double]] = [[reps[0]]]
        for t in reps.dropFirst() {
            if t - clusters[clusters.count - 1].last! <= maxInterRepS {
                clusters[clusters.count - 1].append(t)
            } else {
                clusters.append([t])
            }
        }
        var sets: [ExerciseSetSegment] = []
        for cl in clusters where cl.count >= minRepsPerSet {
            let i0 = max(0, Int(((cl[0] - 1.0) * sampleRateHz).rounded()))
            let i1 = min(ax.count, Int(((cl.last! + 0.5) * sampleRateHz).rounded()))
            let (ex, conf) = classifyWindow(
                ax: Array(ax[i0..<i1]), ay: Array(ay[i0..<i1]), az: Array(az[i0..<i1]),
                gxDPS: gxDPS.map { Array($0[i0..<min($0.count, i1)]) },
                gyDPS: gyDPS.map { Array($0[i0..<min($0.count, i1)]) },
                gzDPS: gzDPS.map { Array($0[i0..<min($0.count, i1)]) }
            )
            sets.append(ExerciseSetSegment(
                startUnix: startUnix + max(0, cl[0] - 1.0),
                endUnix: startUnix + cl.last!,
                exercise: ex, repCount: cl.count, confidence: conf, source: source
            ))
        }
        var rests: [RestSegment] = []
        for i in 1..<sets.count {
            let dur = sets[i].startUnix - sets[i - 1].endUnix
            if dur >= 10.0 {
                rests.append(RestSegment(startUnix: sets[i - 1].endUnix, endUnix: sets[i].startUnix, durationSeconds: dur))
            }
        }
        return Summary(sets: sets, rests: rests, totalReps: sets.reduce(0) { $0 + $1.repCount })
    }
}

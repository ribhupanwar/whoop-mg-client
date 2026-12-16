import Foundation

/// Causal gym exercise recognition, repetition counting, and set/rest segmentation
/// over R21 100 Hz 6-DOF IMU (or R22 Tag-6 25 Hz 3-axis fallback).
/// Supports all 12 Phase 38 exercises plus unknown rejection, partial-rep rejection,
/// and superset transition splitting.
enum GymExerciseIntelligence {
    enum ExerciseKind: String, Codable, Equatable, CaseIterable {
        case benchPress = "bench_press"
        case chestPress = "chest_press"
        case shoulderPress = "shoulder_press"
        case bicepCurl = "bicep_curl"
        case tricepExtension = "tricep_extension"
        case squat
        case deadlift
        case lunge
        case dumbbellRow = "dumbbell_row"
        case lateralRaise = "lateral_raise"
        case pushUp = "push_up"
        case pullUp = "pull_up"
        case unknown
    }

    struct ExerciseSetSegment: Codable, Equatable {
        let startUnix: Double
        let endUnix: Double
        let exercise: ExerciseKind
        let repCount: Int
        let confidence: Double
        let source: String
        var partialRepsRejected: Int = 0
        var shadow70DExercise: ExerciseKind? = nil
        var shadow70DConfidence: Double? = nil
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

    private static func l2Normalize(_ v: [Double]) -> [Double] {
        let n = v.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        guard n > 1e-12 else { return [Double](repeating: 0, count: v.count) }
        return v.map { $0 / n }
    }

    private static let baseCenters14D: [ExerciseKind: [[Double]]] = [
        .shoulderPress: [
            [0.16, 0.90, 0.25, 0.02, 0.96, 0.02, 0.25, 0.78, 0.14, 0.08, 0.82, 0.04, 0.56, 0.55],
            [0.20, 0.86, 0.30, 0.06, 0.90, 0.04, 0.32, 0.72, 0.18, 0.10, 0.78, 0.10, 0.58, 0.45],
            [0.12, 0.94, 0.18, 0.04, 0.92, 0.04, 0.22, 0.76, 0.16, 0.08, 0.88, 0.08, 0.55, 0.60],
        ],
        .chestPress: [
            [0.25, 0.85, 0.35, 0.02, 0.02, 0.96, 0.26, 0.78, 0.14, 0.08, 0.75, 0.98, 0.56, 0.45],
            [0.20, 0.82, 0.44, 0.06, 0.08, 0.86, 0.30, 0.74, 0.16, 0.10, 0.69, 0.92, 0.58, 0.40],
            [0.30, 0.88, 0.26, 0.04, 0.06, 0.90, 0.22, 0.76, 0.16, 0.08, 0.81, 0.94, 0.55, 0.50],
        ],
        .benchPress: [
            [0.16, 0.22, 0.92, 0.02, 0.02, 0.96, 0.25, 0.78, 0.14, 0.08, 0.15, 0.98, 0.56, 0.45],
            [0.22, 0.28, 0.88, 0.06, 0.06, 0.88, 0.28, 0.74, 0.16, 0.10, 0.20, 0.94, 0.58, 0.42],
            [0.12, 0.16, 0.96, 0.04, 0.04, 0.92, 0.22, 0.76, 0.16, 0.08, 0.10, 0.96, 0.55, 0.48],
        ],
        .squat: [
            [0.20, 0.92, 0.20, 0.02, 0.90, 0.08, 0.14, 0.78, 0.14, 0.08, 0.86, 0.10, 0.56, 0.35],
            [0.24, 0.88, 0.26, 0.06, 0.82, 0.12, 0.18, 0.72, 0.18, 0.10, 0.81, 0.18, 0.58, 0.32],
            [0.14, 0.95, 0.15, 0.04, 0.88, 0.08, 0.10, 0.76, 0.16, 0.08, 0.90, 0.12, 0.55, 0.38],
        ],
        .bicepCurl: [
            [0.18, 0.55, 0.72, 0.02, 0.49, 0.49, 0.95, 0.78, 0.14, 0.08, 0.41, 0.51, 0.56, 0.65],
            [0.22, 0.48, 0.78, 0.06, 0.40, 0.54, 0.98, 0.74, 0.16, 0.10, 0.35, 0.60, 0.58, 0.60],
            [0.14, 0.62, 0.66, 0.04, 0.54, 0.42, 0.88, 0.76, 0.16, 0.08, 0.48, 0.46, 0.55, 0.70],
        ],
        .tricepExtension: [
            [0.14, 0.80, 0.48, 0.04, 0.76, 0.20, 0.86, 0.78, 0.14, 0.08, 0.66, 0.24, 0.56, 0.60],
            [0.18, 0.76, 0.54, 0.08, 0.68, 0.24, 0.92, 0.74, 0.16, 0.10, 0.61, 0.32, 0.58, 0.55],
            [0.12, 0.86, 0.40, 0.04, 0.82, 0.14, 0.80, 0.76, 0.16, 0.08, 0.73, 0.18, 0.55, 0.65],
        ],
        .deadlift: [
            [0.22, 0.88, 0.38, 0.03, 0.68, 0.29, 0.12, 0.78, 0.14, 0.08, 0.75, 0.32, 0.56, 0.30],
            [0.26, 0.82, 0.44, 0.06, 0.60, 0.34, 0.16, 0.72, 0.18, 0.10, 0.69, 0.40, 0.58, 0.28],
            [0.18, 0.92, 0.32, 0.04, 0.74, 0.22, 0.10, 0.76, 0.16, 0.08, 0.80, 0.26, 0.55, 0.34],
        ],
        .lunge: [
            [0.16, 0.95, 0.18, 0.24, 0.72, 0.04, 0.15, 0.78, 0.14, 0.08, 0.88, 0.28, 0.56, 0.35],
            [0.22, 0.90, 0.22, 0.30, 0.64, 0.06, 0.18, 0.72, 0.18, 0.10, 0.84, 0.36, 0.58, 0.32],
            [0.12, 0.96, 0.14, 0.18, 0.78, 0.04, 0.12, 0.76, 0.16, 0.08, 0.91, 0.22, 0.55, 0.38],
        ],
        .dumbbellRow: [
            [0.36, 0.68, 0.62, 0.58, 0.24, 0.18, 0.40, 0.78, 0.14, 0.08, 0.53, 0.76, 0.56, 0.42],
            [0.42, 0.62, 0.66, 0.52, 0.28, 0.20, 0.44, 0.74, 0.16, 0.10, 0.48, 0.72, 0.58, 0.40],
            [0.30, 0.74, 0.56, 0.64, 0.20, 0.16, 0.34, 0.76, 0.16, 0.08, 0.59, 0.80, 0.55, 0.45],
        ],
        .lateralRaise: [
            [0.76, 0.54, 0.28, 0.72, 0.20, 0.08, 0.72, 0.78, 0.14, 0.08, 0.63, 0.80, 0.56, 0.55],
            [0.70, 0.58, 0.34, 0.66, 0.24, 0.10, 0.78, 0.74, 0.16, 0.10, 0.62, 0.76, 0.58, 0.52],
            [0.82, 0.48, 0.22, 0.76, 0.16, 0.08, 0.68, 0.76, 0.16, 0.08, 0.63, 0.84, 0.55, 0.58],
        ],
        .pushUp: [
            [0.58, 0.18, 0.78, 0.06, 0.08, 0.86, 0.08, 0.78, 0.14, 0.08, 0.20, 0.92, 0.56, 0.25],
            [0.52, 0.22, 0.82, 0.08, 0.10, 0.82, 0.12, 0.72, 0.18, 0.10, 0.20, 0.90, 0.58, 0.25],
            [0.64, 0.14, 0.74, 0.08, 0.06, 0.86, 0.06, 0.76, 0.16, 0.08, 0.20, 0.94, 0.55, 0.25],
        ],
        .pullUp: [
            [0.36, 0.90, 0.22, 0.10, 0.82, 0.08, 0.36, 0.78, 0.14, 0.08, 0.84, 0.18, 0.56, 0.42],
            [0.42, 0.86, 0.26, 0.14, 0.76, 0.10, 0.40, 0.74, 0.16, 0.10, 0.80, 0.24, 0.58, 0.40],
            [0.30, 0.93, 0.18, 0.08, 0.86, 0.06, 0.32, 0.76, 0.16, 0.08, 0.88, 0.14, 0.55, 0.45],
        ],
    ]

    private static let multiCentroids14D: [ExerciseKind: [[Double]]] = baseCenters14D.mapValues { $0.map(l2Normalize) }

    static func embedMotionWindow(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil
    ) -> (embedding: [Double], dynRMS: Double, gnorm: Double, crest: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n > 0 else { return ([], 0, 0, 0) }
        let mx = Stats.mean(Array(ax.prefix(n)))
        let my = Stats.mean(Array(ay.prefix(n)))
        let mz = Stats.mean(Array(az.prefix(n)))
        let dx = (0..<n).map { ax[$0] - mx }
        let dy = (0..<n).map { ay[$0] - my }
        let dz = (0..<n).map { az[$0] - mz }
        let vx = Stats.mean(dx.map { $0 * $0 })
        let vy = Stats.mean(dy.map { $0 * $0 })
        let vz = Stats.mean(dz.map { $0 * $0 })
        let vtot = vx + vy + vz
        let dynRMS = max(0.0, vtot).squareRoot()
        let mags = (0..<n).map { (dx[$0] * dx[$0] + dy[$0] * dy[$0] + dz[$0] * dz[$0]).squareRoot() }
        let maxDyn = mags.max() ?? 0.0
        let crest = dynRMS > 1e-6 ? min(1.0, maxDyn / max(1e-6, 4.0 * dynRMS)) : 0.0

        var gnorm = 0.0
        var grot = (0.78, 0.14, 0.08)
        var coherence = 0.35
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            let m = min(n, min(gx.count, min(gy.count, gz.count)))
            if m > 0 {
                let gx2 = Stats.mean((0..<m).map { gx[$0] * gx[$0] })
                let gy2 = Stats.mean((0..<m).map { gy[$0] * gy[$0] })
                let gz2 = Stats.mean((0..<m).map { gz[$0] * gz[$0] })
                let gtot = gx2 + gy2 + gz2
                gnorm = min(1.0, max(0.0, gtot).squareRoot() / 140.0)
                if gtot > 1e-6 { grot = (gx2 / gtot, gy2 / gtot, gz2 / gtot) }
                let domA = (vx >= vy && vx >= vz) ? dx : (vy >= vz ? dy : dz)
                let daRMS = max(1e-9, Stats.mean((0..<m).map { domA[$0] * domA[$0] })).squareRoot()
                let g0RMS = max(1e-9, gx2).squareRoot()
                if daRMS > 1e-6 && g0RMS > 1e-6 {
                    coherence = min(1.0, Stats.mean((0..<m).map { abs(domA[$0] * gx[$0]) }) / (daRMS * g0RMS))
                }
            }
        }
        if gyDPS == nil && gnorm == 0.0 && vtot < 0.03 { gnorm = 0.08 }

        let raw = [
            min(1.0, abs(mx)), min(1.0, abs(my)), min(1.0, abs(mz)),
            vx / max(1e-9, vtot), vy / max(1e-9, vtot), vz / max(1e-9, vtot),
            gnorm, grot.0, grot.1, grot.2,
            min(1.0, max(0.0, 0.5 + 0.5 * (abs(my) - abs(mz)))),
            min(1.0, (vx + vz) / max(1e-9, vtot)),
            crest, coherence,
        ]
        return (l2Normalize(raw), dynRMS, gnorm, crest)
    }

    static func classifyWindow(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        minDynamicG: Double = 0.06
    ) -> (exercise: ExerciseKind, confidence: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 20 else { return (.unknown, 0) }
        let (emb, dynRMS, gnorm, crest) = embedMotionWindow(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS)
        guard dynRMS >= minDynamicG else { return (.unknown, 0) }

        let mx = Stats.mean(Array(ax.prefix(n)))
        let my = Stats.mean(Array(ay.prefix(n)))
        let mz = Stats.mean(Array(az.prefix(n)))
        let vx = Stats.mean((0..<n).map { (ax[$0] - mx) * (ax[$0] - mx) })
        let vy = Stats.mean((0..<n).map { (ay[$0] - my) * (ay[$0] - my) })
        let vz = Stats.mean((0..<n).map { (az[$0] - mz) * (az[$0] - mz) })
        let vtot = vx + vy + vz

        let scored = multiCentroids14D.map { kind, protos in
            let maxSim = protos.map { p in zip(emb, p).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (kind, maxSim)
        }.sorted { $0.1 > $1.1 }
        var best = scored[0]

        let maxAxisFrac = max(vx, max(vy, vz)) / max(1e-9, vtot)
        if crest >= 0.65 && maxAxisFrac < 0.75 {
            return (.unknown, max(0.0, best.1 * 0.65))
        }

        if [.shoulderPress, .squat, .pullUp, .deadlift, .lunge].contains(best.0), vy >= 0.42 * vtot {
            let ySlice = ay.prefix(n)
            let p2p = (ySlice.max() ?? 0) - (ySlice.min() ?? 0)
            if vx / vtot >= 0.16 {
                best.0 = .lunge
            } else if abs(mx) >= 0.30 && gnorm >= 0.16 {
                best.0 = .pullUp
            } else if abs(mz) >= 0.32 && vz / vtot >= 0.18 && p2p < 0.85 {
                best.0 = .deadlift
            } else if p2p >= 0.85 || (gnorm >= 0.12 && abs(mx) < 0.25) {
                best.0 = .shoulderPress
            } else {
                best.0 = .squat
            }
        } else if [.chestPress, .benchPress, .pushUp].contains(best.0), vz >= 0.45 * vtot {
            if abs(mx) >= 0.45 && gnorm <= 0.08 {
                best.0 = .pushUp
            } else {
                best.0 = abs(my) > abs(mz) ? .chestPress : .benchPress
            }
        } else if best.0 == .bicepCurl || best.0 == .tricepExtension {
            best.0 = (vy / vtot >= 0.62 && abs(my) > abs(mz)) ? .tricepExtension : .bicepCurl
        } else if best.0 == .dumbbellRow || best.0 == .lateralRaise {
            best.0 = (abs(mx) >= 0.55 && gnorm >= 0.35) ? .lateralRaise : .dumbbellRow
        }

        if best.1 < 0.78 { return (.unknown, best.1) }
        return (best.0, min(0.99, best.1))
    }

    static func embedMotionWindow64D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 10 else { return [Double](repeating: 0, count: 64) }
        let (emb14, _, _, _) = embedMotionWindow(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS)
        let gxSeq = (gxDPS?.count ?? 0) >= n ? Array(gxDPS!.prefix(n)) : [Double](repeating: 0, count: n)
        let gySeq = (gyDPS?.count ?? 0) >= n ? Array(gyDPS!.prefix(n)) : [Double](repeating: 0, count: n)
        let gzSeq = (gzDPS?.count ?? 0) >= n ? Array(gzDPS!.prefix(n)) : [Double](repeating: 0, count: n)
        let binSz = max(1, Int((sampleRateHz / 10.0).rounded()))
        func downsample(_ arr: [Double]) -> [Double] {
            var out: [Double] = []
            var i = 0
            while i <= max(0, n - binSz) {
                out.append(Stats.mean(Array(arr[i..<min(n, i + binSz)])))
                i += binSz
            }
            return out.isEmpty ? [0.0] : out
        }
        let cols = [downsample(Array(ax.prefix(n))), downsample(Array(ay.prefix(n))), downsample(Array(az.prefix(n))),
                    downsample(gxSeq), downsample(gySeq), downsample(gzSeq)]
        var feats = emb14
        for col in cols {
            let m = Stats.mean(col)
            let c = col.map { $0 - m }
            let e = c.reduce(0.0) { $0 + $1 * $1 }
            feats.append((e / Double(col.count)).squareRoot())
            for lag in [5, 10] {
                if e > 1e-12 && c.count > lag {
                    let s = (lag..<c.count).reduce(0.0) { $0 + c[$1] * c[$1 - lag] }
                    feats.append(s / e)
                } else { feats.append(0.0) }
            }
        }
        for col in cols {
            let m = Stats.mean(col)
            let c = col.map { $0 - m }
            let e = c.reduce(0.0) { $0 + $1 * $1 }
            feats.append(m)
            for lag in [20, 30] {
                if e > 1e-12 && c.count > lag {
                    let s = (lag..<c.count).reduce(0.0) { $0 + c[$1] * c[$1 - lag] }
                    feats.append(s / e)
                } else { feats.append(0.0) }
            }
            let srt = col.sorted()
            feats.append(srt[min(srt.count - 1, Int(0.1 * Double(srt.count)))])
            feats.append(srt[min(srt.count - 1, Int(0.9 * Double(srt.count)))])
        }
        let amag = (0..<n).map { (ax[$0] * ax[$0] + ay[$0] * ay[$0] + az[$0] * az[$0]).squareRoot() }
        let am = Stats.mean(amag)
        feats.append(am)
        feats.append(Stats.mean(amag.map { ($0 - am) * ($0 - am) }).squareRoot())
        return l2Normalize(Array(feats.prefix(64)))
    }

    static func embedMotionWindow70D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 10 else { return [Double](repeating: 0, count: 70) }
        let f64 = embedMotionWindow64D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let mx = Stats.mean(Array(ax.prefix(n))), my = Stats.mean(Array(ay.prefix(n))), mz = Stats.mean(Array(az.prefix(n)))
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let gh = (mx / gm, my / gm, mz / gm)

        var parVals: [Double] = []; parVals.reserveCapacity(n)
        var perpSq = 0.0, totSq = 0.0
        for i in 0..<n {
            let dx = ax[i] - mx, dy = ay[i] - my, dz = az[i] - mz
            let p = dx * gh.0 + dy * gh.1 + dz * gh.2
            let d2 = dx * dx + dy * dy + dz * dz
            parVals.append(p)
            perpSq += max(0.0, d2 - p * p)
            totSq += d2
        }
        let meanTot = max(1e-9, totSq / Double(n))
        let parE = Stats.mean(parVals.map { $0 * $0 }) / meanTot
        let perpE = (perpSq / Double(n)) / meanTot

        let alpha = min(0.08, 1.0 / max(8.0, 0.8 * sampleRateHz))
        var bx = ax[0], by = ay[0], bz = az[0]
        var minDot = 1.0, maxDot = -1.0
        for i in 0..<n {
            bx = (1.0 - alpha) * bx + alpha * ax[i]
            by = (1.0 - alpha) * by + alpha * ay[i]
            bz = (1.0 - alpha) * bz + alpha * az[i]
            let bm = max(1e-6, (bx * bx + by * by + bz * bz).squareRoot())
            let d = (bx * gh.0 + by * gh.1 + bz * gh.2) / bm
            if d < minDot { minDot = d }
            if d > maxDot { maxDot = d }
        }
        let tiltSweep = min(2.0, max(0.0, maxDot - minDot))
        let parRMS = max(1e-6, Stats.mean(parVals.map { $0 * $0 }).squareRoot())
        let skewG = max(-3.0, min(3.0, Stats.mean(parVals.map { pow($0 / parRMS, 3) })))
        var gParFrac = 0.0, rotParRatio = 0.0
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS, gx.count >= n, gy.count >= n, gz.count >= n {
            let gPar = Stats.mean((0..<n).map { let p = gx[$0]*gh.0 + gy[$0]*gh.1 + gz[$0]*gh.2; return p*p })
            let gTot = max(1e-6, Stats.mean((0..<n).map { gx[$0]*gx[$0] + gy[$0]*gy[$0] + gz[$0]*gz[$0] }))
            gParFrac = gPar / gTot
            rotParRatio = min(4.0, gTot.squareRoot() / max(0.08, parRMS * 140.0))
        }
        return l2Normalize(f64 + [parE, perpE, tiltSweep, skewG, gParFrac, rotParRatio])
    }

    static func classifyShadow70D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> (exercise: ExerciseKind, confidence: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 20 else { return (.unknown, 0) }
        let e70 = embedMotionWindow70D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let (emb14, _, _, _) = embedMotionWindow(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS)
        let diffParPerp = e70[64] - e70[65]
        let tiltSweep = e70[66]
        let scored = multiCentroids14D.map { kind, protos -> (ExerciseKind, Double) in
            let baseS = protos.map { p in zip(emb14, p).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            var adj = 0.0
            if [.shoulderPress, .squat, .pullUp, .deadlift].contains(kind) { adj = 0.25 * diffParPerp }
            else if [.chestPress, .benchPress, .pushUp].contains(kind) { adj = -0.25 * diffParPerp }
            else if [.lateralRaise, .bicepCurl].contains(kind) { adj = 0.20 * tiltSweep }
            return (kind, baseS + adj)
        }.sorted { $0.1 > $1.1 }
        let best = scored[0]
        if best.1 < 0.70 { return (.unknown, max(0.0, best.1)) }
        return (best.0, min(0.99, max(0.0, best.1)))
    }

    static func buildTemporalRepWindow11Ch(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [[Double]] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n > 0 else { return [] }
        let alpha = min(0.05, 1.0 / max(10.0, 2.5 * sampleRateHz))
        let w0 = min(n, max(5, Int(sampleRateHz)))
        var bx = Stats.mean(Array(ax.prefix(w0))), by = Stats.mean(Array(ay.prefix(w0))), bz = Stats.mean(Array(az.prefix(w0)))
        let d2r = Double.pi / 180.0
        var out: [[Double]] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            bx = (1.0 - alpha) * bx + alpha * ax[i]
            by = (1.0 - alpha) * by + alpha * ay[i]
            bz = (1.0 - alpha) * bz + alpha * az[i]
            let ux = ax[i] - bx, uy = ay[i] - by, uz = az[i] - bz
            let rx = (gxDPS != nil && i < gxDPS!.count) ? gxDPS![i] * d2r : 0.0
            let ry = (gyDPS != nil && i < gyDPS!.count) ? gyDPS![i] * d2r : 0.0
            let rz = (gzDPS != nil && i < gzDPS!.count) ? gzDPS![i] * d2r : 0.0
            let umag = (ux * ux + uy * uy + uz * uz).squareRoot()
            let rmag = (rx * rx + ry * ry + rz * rz).squareRoot()
            out.append([ux, uy, uz, rx, ry, rz, bx, by, bz, umag, rmag])
        }
        return out
    }

    private static let rotationalExercises: Set<ExerciseKind> = [
        .lateralRaise, .bicepCurl, .tricepExtension, .dumbbellRow
    ]

    private static func countRepsDetailed(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75,
        exerciseHint: ExerciseKind? = nil
    ) -> (reps: [Double], partialRejected: Int) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= max(10, Int(sampleRateHz)) else { return ([], 0) }
        let alpha = min(0.05, 1.0 / max(10.0, 2.5 * sampleRateHz))
        let w0 = min(n, max(5, Int(sampleRateHz)))
        var bx = Stats.mean(Array(ax.prefix(w0))), by = Stats.mean(Array(ay.prefix(w0))), bz = Stats.mean(Array(az.prefix(w0)))
        var dx = [Double](); dx.reserveCapacity(n)
        var dy = [Double](); dy.reserveCapacity(n)
        var dz = [Double](); dz.reserveCapacity(n)
        for i in 0..<n {
            bx = (1.0 - alpha) * bx + alpha * ax[i]
            by = (1.0 - alpha) * by + alpha * ay[i]
            bz = (1.0 - alpha) * bz + alpha * az[i]
            dx.append(ax[i] - bx); dy.append(ay[i] - by); dz.append(az[i] - bz)
        }
        let stds = [
            Stats.mean(dx.map { $0 * $0 }).squareRoot(),
            Stats.mean(dy.map { $0 * $0 }).squareRoot(),
            Stats.mean(dz.map { $0 * $0 }).squareRoot(),
        ]
        var rawLin: [Double] = []
        if exerciseHint != nil {
            if stds[0] >= stds[1] && stds[0] >= stds[2] { rawLin = dx }
            else if stds[1] >= stds[2] { rawLin = dy }
            else { rawLin = dz }
        } else {
            let chunk = max(10, Int((2.0 * sampleRateHz).rounded()))
            rawLin.reserveCapacity(n)
            var base = 0
            while base < n {
                let end = min(n, base + chunk)
                let svx = Stats.mean((base..<end).map { dx[$0] * dx[$0] })
                let svy = Stats.mean((base..<end).map { dy[$0] * dy[$0] })
                let svz = Stats.mean((base..<end).map { dz[$0] * dz[$0] })
                if svx >= svy && svx >= svz { rawLin.append(contentsOf: dx[base..<end]) }
                else if svy >= svz { rawLin.append(contentsOf: dy[base..<end]) }
                else { rawLin.append(contentsOf: dz[base..<end]) }
                base = end
            }
        }
        var useRotational = false
        if let hint = exerciseHint, hint != .unknown {
            useRotational = rotationalExercises.contains(hint)
        } else if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            let m = min(n, min(gx.count, min(gy.count, gz.count)))
            if m > 0 {
                let gMax = [
                    Stats.mean((0..<m).map { gx[$0] * gx[$0] }).squareRoot(),
                    Stats.mean((0..<m).map { gy[$0] * gy[$0] }).squareRoot(),
                    Stats.mean((0..<m).map { gz[$0] * gz[$0] }).squareRoot(),
                ].max() ?? 0.0
                if gMax > 45.0 && (gMax / 140.0) > (stds.max() ?? 0.0) * 1.15 { useRotational = true }
            }
        }
        if exerciseHint == .shoulderPress {
            let mx = Stats.mean(Array(ax.prefix(n))), my = Stats.mean(Array(ay.prefix(n))), mz = Stats.mean(Array(az.prefix(n)))
            let gm = max(1e-6, (mx*mx + my*my + mz*mz).squareRoot())
            let gh = (mx / gm, my / gm, mz / gm)
            let gProj = (0..<n).map { dx[$0]*gh.0 + dy[$0]*gh.1 + dz[$0]*gh.2 }
            if Stats.mean(gProj.map { $0 * $0 }).squareRoot() >= 0.70 * (stds.max() ?? 0.0) {
                rawLin = gProj
            }
        }
        let raw: [Double]
        if useRotational {
            raw = rawLin
        } else {
            let rho = exp(-1.0 / (0.65 * sampleRateHz))
            var vel = [Double](); vel.reserveCapacity(n)
            var vAcc = 0.0
            let scaleV = (1.0 / sampleRateHz) * 6.0
            for a in rawLin { vAcc = rho * vAcc + a * scaleV; vel.append(vAcc) }
            raw = vel
        }
        let win = max(3, Int((0.28 * sampleRateHz).rounded()))
        var smooth = [Double](repeating: 0, count: n)
        for i in 0..<n { smooth[i] = Stats.mean(Array(raw[max(0, i - win + 1)...i])) }

        let step10 = max(1, Int((sampleRateHz / 10.0).rounded()))
        var s10: [Double] = []
        var si = 0
        while si < n { s10.append(smooth[si]); si += step10 }
        var minGapS = useRotational ? 0.85 : max(minPeriodS, exerciseHint != nil ? 1.00 : minPeriodS)
        if s10.count >= 60 && !useRotational {
            let m10 = Stats.mean(s10)
            let c10 = s10.map { $0 - m10 }
            let e10 = c10.reduce(0.0) { $0 + $1 * $1 }
            if e10 > 1e-9 {
                var acf: [Int: Double] = [:]
                for lag in 10..<min(46, c10.count / 2) {
                    acf[lag] = (lag..<c10.count).reduce(0.0) { $0 + c10[$1] * c10[$1 - lag] } / e10
                }
                if var bestLag = acf.max(by: { $0.value < $1.value })?.key {
                    let bestVal = acf[bestLag] ?? 0.0
                    let dbl = bestLag * 2
                    for candD in [dbl - 1, dbl, dbl + 1] {
                        if let v = acf[candD], v > 1.05 * max(0.0, bestVal), v >= 0.25 {
                            bestLag = candD
                            break
                        }
                    }
                    if (acf[bestLag] ?? 0.0) >= 0.25 {
                        minGapS = max(minGapS, 0.70 * (Double(bestLag) / 10.0))
                    }
                }
            }
        }
        let srt = smooth.sorted()
        let dynRange = srt[min(n - 1, Int(0.90 * Double(n)))] - srt[Int(0.10 * Double(n))]
        let effProm = dynRange >= 0.05 ? max(minProminence, 0.28 * dynRange) : minProminence
        let minGap = max(2, Int((minGapS * sampleRateHz).rounded()))
        var cands: [(t: Double, rom: Double)] = []
        var lookingForPeak = true
        var curMin = smooth[0], curMax = smooth[0]
        var lastRep = -minGap
        for i in 1..<n {
            let v = smooth[i]
            if lookingForPeak {
                if v > curMax { curMax = v }
                if v < curMin { curMin = v }
                let rom = curMax - curMin
                if rom >= effProm && curMax - v >= effProm * 0.40 && (i - lastRep) >= minGap {
                    cands.append((Double(i) / sampleRateHz, rom))
                    lastRep = i; lookingForPeak = false; curMin = v
                }
            } else {
                if v < curMin { curMin = v }
                if v > curMax { curMax = v }
                if v - curMin >= effProm * 0.40 { lookingForPeak = true; curMax = v }
            }
        }
        if lookingForPeak, (curMax - curMin) >= effProm, (n - 1 - lastRep) >= minGap {
            cands.append((Double(n - 1) / sampleRateHz, curMax - curMin))
        }
        guard cands.count > 2 else { return (cands.map(\.t), 0) }
        let sortedRoms = cands.map(\.rom).sorted()
        let upper = Array(sortedRoms.dropFirst(sortedRoms.count / 2))
        let refRom = upper.isEmpty ? (sortedRoms.last ?? 0) : Stats.median(upper)
        let floor = max(effProm * 0.85, 0.42 * refRom)
        let kept = cands.filter { $0.rom >= floor }.map(\.t)
        return (kept, cands.count - kept.count)
    }

    static func countRepsCausal(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75,
        exerciseHint: ExerciseKind? = nil
    ) -> [Double] {
        countRepsDetailed(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS,
            sampleRateHz: sampleRateHz, minProminence: minProminence, minPeriodS: minPeriodS,
            exerciseHint: exerciseHint
        ).reps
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
        let detailed = countRepsDetailed(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let reps = detailed.reps
        guard reps.count >= minRepsPerSet else { return Summary(sets: [], rests: [], totalReps: 0) }
        var clusters: [[Double]] = [[reps[0]]]
        for t in reps.dropFirst() {
            if t - clusters[clusters.count - 1].last! <= maxInterRepS {
                clusters[clusters.count - 1].append(t)
            } else {
                clusters.append([t])
            }
        }
        var splitClusters: [[Double]] = []
        for cl in clusters {
            if cl.count < minRepsPerSet * 2 {
                splitClusters.append(cl)
                continue
            }
            var subLabels: [ExerciseKind] = []
            for idxR in cl.indices {
                let loR = max(0, idxR - 1)
                let hiR = min(cl.count - 1, idxR + 1)
                let s0 = max(0, Int(((cl[loR] - 0.8) * sampleRateHz).rounded()))
                let s1 = min(ax.count, Int(((cl[hiR] + 0.5) * sampleRateHz).rounded()))
                let (exI, _) = classifyWindow(
                    ax: Array(ax[s0..<s1]), ay: Array(ay[s0..<s1]), az: Array(az[s0..<s1]),
                    gxDPS: gxDPS.map { Array($0[s0..<min($0.count, s1)]) },
                    gyDPS: gyDPS.map { Array($0[s0..<min($0.count, s1)]) },
                    gzDPS: gzDPS.map { Array($0[s0..<min($0.count, s1)]) }
                )
                subLabels.append(exI)
            }
            var splitAt: Int? = nil
            for k in minRepsPerSet...(cl.count - minRepsPerSet) {
                let leftEx = subLabels[..<k].filter { $0 != .unknown }
                let rightEx = subLabels[k...].filter { $0 != .unknown }
                if let lDom = Dictionary(grouping: leftEx, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key,
                   let rDom = Dictionary(grouping: rightEx, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key,
                   lDom != rDom,
                   leftEx.filter({ $0 == lDom }).count >= k - 1,
                   rightEx.filter({ $0 == rDom }).count >= (cl.count - k) - 1 {
                    splitAt = k
                    break
                }
            }
            if let splitAt {
                splitClusters.append(Array(cl[..<splitAt]))
                splitClusters.append(Array(cl[splitAt...]))
            } else {
                splitClusters.append(cl)
            }
        }

        var sets: [ExerciseSetSegment] = []
        for (idxCl, cl) in splitClusters.enumerated() where cl.count >= minRepsPerSet {
            let i0 = max(0, Int(((cl[0] - 1.0) * sampleRateHz).rounded()))
            let i1 = min(ax.count, Int(((cl.last! + 0.5) * sampleRateHz).rounded()))
            let gxS = gxDPS.map { Array($0[i0..<min($0.count, i1)]) }
            let gyS = gyDPS.map { Array($0[i0..<min($0.count, i1)]) }
            let gzS = gzDPS.map { Array($0[i0..<min($0.count, i1)]) }
            let (ex, conf) = classifyWindow(ax: Array(ax[i0..<i1]), ay: Array(ay[i0..<i1]), az: Array(az[i0..<i1]), gxDPS: gxS, gyDPS: gyS, gzDPS: gzS)
            let (shEx, shConf) = classifyShadow70D(ax: Array(ax[i0..<i1]), ay: Array(ay[i0..<i1]), az: Array(az[i0..<i1]), gxDPS: gxS, gyDPS: gyS, gzDPS: gzS, sampleRateHz: sampleRateHz)
            let w0Pad = max(0, i0 - Int((1.5 * sampleRateHz).rounded()))
            let w1Pad = min(ax.count, i1 + Int((1.5 * sampleRateHz).rounded()))
            let cc = countRepsDetailed(
                ax: Array(ax[w0Pad..<w1Pad]), ay: Array(ay[w0Pad..<w1Pad]), az: Array(az[w0Pad..<w1Pad]),
                gxDPS: gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS: gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS: gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                sampleRateHz: sampleRateHz, exerciseHint: ex
            )
            let tLo = Double(i0 - w0Pad) / sampleRateHz - 0.5
            let tHi = Double(i1 - w0Pad) / sampleRateHz + 0.5
            let ccIn = cc.reps.filter { $0 >= tLo && $0 <= tHi }
            let useCC = ccIn.count >= minRepsPerSet && abs(ccIn.count - cl.count) <= max(2, cl.count / 2)
            let repCnt = useCC ? ccIn.count : cl.count
            let rejCnt = max(idxCl == 0 ? detailed.partialRejected : 0, useCC ? cc.partialRejected : 0)
            sets.append(ExerciseSetSegment(
                startUnix: startUnix + max(0, cl[0] - 1.0),
                endUnix: startUnix + cl.last!,
                exercise: ex, repCount: repCnt, confidence: conf, source: source,
                partialRepsRejected: rejCnt,
                shadow70DExercise: shEx,
                shadow70DConfidence: shConf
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

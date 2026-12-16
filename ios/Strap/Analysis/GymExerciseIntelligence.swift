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
        .shoulderPress:   [0.16, 0.90, 0.25, 0.02, 0.96, 0.02, 0.16],
        .chestPress:      [0.25, 0.85, 0.35, 0.02, 0.02, 0.96, 0.16],
        .benchPress:      [0.16, 0.22, 0.92, 0.02, 0.02, 0.96, 0.15],
        .squat:           [0.20, 0.92, 0.20, 0.02, 0.90, 0.08, 0.06],
        .bicepCurl:       [0.18, 0.55, 0.72, 0.02, 0.49, 0.49, 0.92],
        .tricepExtension: [0.14, 0.80, 0.48, 0.04, 0.76, 0.20, 0.68],
        .deadlift:        [0.22, 0.88, 0.38, 0.03, 0.68, 0.29, 0.06],
        .lunge:           [0.16, 0.95, 0.18, 0.24, 0.72, 0.04, 0.08],
        .dumbbellRow:     [0.36, 0.68, 0.62, 0.58, 0.24, 0.18, 0.24],
        .lateralRaise:    [0.76, 0.54, 0.28, 0.72, 0.20, 0.08, 0.48],
        .pushUp:          [0.58, 0.18, 0.78, 0.06, 0.08, 0.86, 0.04],
        .pullUp:          [0.36, 0.90, 0.22, 0.10, 0.82, 0.08, 0.22]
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

        if best.1 < 0.72 { return (.unknown, best.1) }
        return (best.0, min(0.99, best.1))
    }

    private static func countRepsDetailed(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75
    ) -> (reps: [Double], partialRejected: Int) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= max(10, Int(sampleRateHz)) else { return ([], 0) }
        let chunk = max(10, Int((2.0 * sampleRateHz).rounded()))
        var raw: [Double] = []
        raw.reserveCapacity(n)
        var base = 0
        while base < n {
            let end = min(n, base + chunk)
            let smx = Stats.mean(Array(ax[base..<end]))
            let smy = Stats.mean(Array(ay[base..<end]))
            let smz = Stats.mean(Array(az[base..<end]))
            let svx = Stats.mean((base..<end).map { (ax[$0] - smx) * (ax[$0] - smx) })
            let svy = Stats.mean((base..<end).map { (ay[$0] - smy) * (ay[$0] - smy) })
            let svz = Stats.mean((base..<end).map { (az[$0] - smz) * (az[$0] - smz) })
            if svx >= svy && svx >= svz {
                for i in base..<end { raw.append(ax[i] - smx) }
            } else if svy >= svz {
                for i in base..<end { raw.append(ay[i] - smy) }
            } else {
                for i in base..<end { raw.append(az[i] - smz) }
            }
            base = end
        }
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            let m = min(n, min(gx.count, min(gy.count, gz.count)))
            if m > 0 {
                let gxRMS = Stats.mean((0..<m).map { gx[$0] * gx[$0] }).squareRoot()
                let vtot = Stats.mean(raw.map { $0 * $0 })
                if gxRMS > 45.0 && vtot < 0.08 {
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
        var cands: [(t: Double, rom: Double)] = []
        var lookingForPeak = true
        var curMin = smooth[0]
        var curMax = smooth[0]
        var lastRep = -minGap
        for i in 1..<smooth.count {
            let v = smooth[i]
            if lookingForPeak {
                if v > curMax { curMax = v }
                if v < curMin { curMin = v }
                let rom = curMax - curMin
                if rom >= minProminence && curMax - v >= minProminence * 0.45 {
                    if i - lastRep >= minGap {
                        cands.append((Double(i) / sampleRateHz, rom))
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
            cands.append((Double(smooth.count - 1) / sampleRateHz, curMax - curMin))
        }
        guard cands.count > 2 else { return (cands.map(\.t), 0) }
        let sortedRoms = cands.map(\.rom).sorted()
        let upper = Array(sortedRoms.dropFirst(sortedRoms.count / 2))
        let refRom = upper.isEmpty ? (sortedRoms.last ?? 0) : Stats.median(upper)
        let floor = max(minProminence, 0.48 * refRom)
        let kept = cands.filter { $0.rom >= floor }.map(\.t)
        return (kept, cands.count - kept.count)
    }

    static func countRepsCausal(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75
    ) -> [Double] {
        countRepsDetailed(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS,
            sampleRateHz: sampleRateHz, minProminence: minProminence, minPeriodS: minPeriodS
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
            let (ex, conf) = classifyWindow(
                ax: Array(ax[i0..<i1]), ay: Array(ay[i0..<i1]), az: Array(az[i0..<i1]),
                gxDPS: gxDPS.map { Array($0[i0..<min($0.count, i1)]) },
                gyDPS: gyDPS.map { Array($0[i0..<min($0.count, i1)]) },
                gzDPS: gzDPS.map { Array($0[i0..<min($0.count, i1)]) }
            )
            sets.append(ExerciseSetSegment(
                startUnix: startUnix + max(0, cl[0] - 1.0),
                endUnix: startUnix + cl.last!,
                exercise: ex, repCount: cl.count, confidence: conf, source: source,
                partialRepsRejected: idxCl == 0 ? detailed.partialRejected : 0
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

import Foundation

/// Causal gym exercise recognition, repetition counting, and set/rest segmentation
/// over R21 100 Hz 6-DOF IMU (or R22 Tag-6 25 Hz 3-axis fallback).
/// Supports all 12 Phase 38 exercises plus unknown rejection, partial-rep rejection,
/// and superset transition splitting.
enum GymExerciseIntelligence {
    enum ExerciseFamily: String, Codable, Equatable, CaseIterable {
        case press
        case lowerHinge = "lower_hinge"
        case rotationalIsolation = "rotational_isolation"
        case unknown
    }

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

        var family: ExerciseFamily {
            switch self {
            case .benchPress, .chestPress, .shoulderPress, .pushUp: return .press
            case .squat, .deadlift, .lunge, .pullUp: return .lowerHinge
            case .bicepCurl, .tricepExtension, .dumbbellRow, .lateralRaise: return .rotationalIsolation
            case .unknown: return .unknown
            }
        }
    }

    struct RepEvent: Codable, Equatable {
        let onsetS: Double
        let peakS: Double
        let returnS: Double
        let completionS: Double
        let rom: Double
        var confidence: Double = 1.0

        var concentricS: Double { max(0.0, peakS - onsetS) }
        var eccentricS: Double { max(0.0, completionS - peakS) }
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
        var shadowCanonicalExercise: ExerciseKind? = nil
        var shadowCanonicalConfidence: Double? = nil
        var shadowFamily: ExerciseFamily? = nil
        var shadowHierarchicalExercise: ExerciseKind? = nil
        var shadowHierarchicalConfidence: Double? = nil
        var unilateralAlternating: Bool = false
        var observedSingleWristReps: Int = 0
        var inferredAlternatingTotalReps: Int? = nil
        var repEvents: [RepEvent] = []
        var titanV2Exercise: String? = nil
        var titanV2Confidence: Double? = nil
        var titanV2TopCandidates: [TitanCandidate] = []
        var stageERepCount: Int? = nil
        var stageEChannel: String? = nil
        var stageEPeriodicSet: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case startUnix, endUnix, exercise, repCount, confidence, source
            case partialRepsRejected, shadow70DExercise, shadow70DConfidence
            case shadowCanonicalExercise, shadowCanonicalConfidence
            case shadowFamily, shadowHierarchicalExercise, shadowHierarchicalConfidence
            case unilateralAlternating, observedSingleWristReps, inferredAlternatingTotalReps, repEvents
            case titanV2Exercise, titanV2Confidence, titanV2TopCandidates
            case stageERepCount, stageEChannel, stageEPeriodicSet
        }

        init(
            startUnix: Double,
            endUnix: Double,
            exercise: ExerciseKind,
            repCount: Int,
            confidence: Double,
            source: String,
            partialRepsRejected: Int = 0,
            shadow70DExercise: ExerciseKind? = nil,
            shadow70DConfidence: Double? = nil,
            shadowCanonicalExercise: ExerciseKind? = nil,
            shadowCanonicalConfidence: Double? = nil,
            shadowFamily: ExerciseFamily? = nil,
            shadowHierarchicalExercise: ExerciseKind? = nil,
            shadowHierarchicalConfidence: Double? = nil,
            unilateralAlternating: Bool = false,
            observedSingleWristReps: Int? = nil,
            inferredAlternatingTotalReps: Int? = nil,
            repEvents: [RepEvent] = [],
            titanV2Exercise: String? = nil,
            titanV2Confidence: Double? = nil,
            titanV2TopCandidates: [TitanCandidate] = [],
            stageERepCount: Int? = nil,
            stageEChannel: String? = nil,
            stageEPeriodicSet: Bool? = nil
        ) {
            self.startUnix = startUnix
            self.endUnix = endUnix
            self.exercise = exercise
            self.repCount = repCount
            self.confidence = confidence
            self.source = source
            self.partialRepsRejected = partialRepsRejected
            self.shadow70DExercise = shadow70DExercise
            self.shadow70DConfidence = shadow70DConfidence
            self.shadowCanonicalExercise = shadowCanonicalExercise
            self.shadowCanonicalConfidence = shadowCanonicalConfidence
            self.shadowFamily = shadowFamily
            self.shadowHierarchicalExercise = shadowHierarchicalExercise
            self.shadowHierarchicalConfidence = shadowHierarchicalConfidence
            self.unilateralAlternating = unilateralAlternating
            self.observedSingleWristReps = observedSingleWristReps ?? repCount
            self.inferredAlternatingTotalReps = inferredAlternatingTotalReps
            self.repEvents = repEvents
            self.titanV2Exercise = titanV2Exercise
            self.titanV2Confidence = titanV2Confidence
            self.titanV2TopCandidates = titanV2TopCandidates
            self.stageERepCount = stageERepCount
            self.stageEChannel = stageEChannel
            self.stageEPeriodicSet = stageEPeriodicSet
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            startUnix = try c.decode(Double.self, forKey: .startUnix)
            endUnix = try c.decode(Double.self, forKey: .endUnix)
            exercise = try c.decode(ExerciseKind.self, forKey: .exercise)
            repCount = try c.decode(Int.self, forKey: .repCount)
            confidence = try c.decode(Double.self, forKey: .confidence)
            source = try c.decode(String.self, forKey: .source)
            partialRepsRejected = try c.decodeIfPresent(Int.self, forKey: .partialRepsRejected) ?? 0
            shadow70DExercise = try c.decodeIfPresent(ExerciseKind.self, forKey: .shadow70DExercise)
            shadow70DConfidence = try c.decodeIfPresent(Double.self, forKey: .shadow70DConfidence)
            shadowCanonicalExercise = try c.decodeIfPresent(ExerciseKind.self, forKey: .shadowCanonicalExercise)
            shadowCanonicalConfidence = try c.decodeIfPresent(Double.self, forKey: .shadowCanonicalConfidence)
            shadowFamily = try c.decodeIfPresent(ExerciseFamily.self, forKey: .shadowFamily)
            shadowHierarchicalExercise = try c.decodeIfPresent(ExerciseKind.self, forKey: .shadowHierarchicalExercise)
            shadowHierarchicalConfidence = try c.decodeIfPresent(Double.self, forKey: .shadowHierarchicalConfidence)
            unilateralAlternating = try c.decodeIfPresent(Bool.self, forKey: .unilateralAlternating) ?? false
            observedSingleWristReps = try c.decodeIfPresent(Int.self, forKey: .observedSingleWristReps) ?? repCount
            inferredAlternatingTotalReps = try c.decodeIfPresent(Int.self, forKey: .inferredAlternatingTotalReps)
            repEvents = try c.decodeIfPresent([RepEvent].self, forKey: .repEvents) ?? []
            titanV2Exercise = try c.decodeIfPresent(String.self, forKey: .titanV2Exercise)
            titanV2Confidence = try c.decodeIfPresent(Double.self, forKey: .titanV2Confidence)
            titanV2TopCandidates = try c.decodeIfPresent([TitanCandidate].self, forKey: .titanV2TopCandidates) ?? []
            stageERepCount = try c.decodeIfPresent(Int.self, forKey: .stageERepCount)
            stageEChannel = try c.decodeIfPresent(String.self, forKey: .stageEChannel)
            stageEPeriodicSet = try c.decodeIfPresent(Bool.self, forKey: .stageEPeriodicSet)
        }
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

    static func embedCanonicalTemporal56D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 10 else { return [Double](repeating: 0.0, count: 56) }
        let mx = Stats.mean(Array(ax.prefix(n))), my = Stats.mean(Array(ay.prefix(n))), mz = Stats.mean(Array(az.prefix(n)))
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)

        var dx = [Double](); dx.reserveCapacity(n)
        var dy = [Double](); dy.reserveCapacity(n)
        var dz = [Double](); dz.reserveCapacity(n)
        var hx = [Double](); hx.reserveCapacity(n)
        var hy = [Double](); hy.reserveCapacity(n)
        var hzv = [Double](); hzv.reserveCapacity(n)
        var pkI = 0
        var pkMagSq = -1.0
        for i in 0..<n {
            let ux = ax[i] - mx, uy = ay[i] - my, uz = az[i] - mz
            dx.append(ux); dy.append(uy); dz.append(uz)
            let p = ux * eg.0 + uy * eg.1 + uz * eg.2
            let vx = ux - p * eg.0, vy = uy - p * eg.1, vz = uz - p * eg.2
            hx.append(vx); hy.append(vy); hzv.append(vz)
            let msq = vx * vx + vy * vy + vz * vz
            if msq > pkMagSq { pkMagSq = msq; pkI = i }
        }
        let hm = pkMagSq.squareRoot()
        let eh1: (Double, Double, Double)
        if hm > 1e-4 {
            eh1 = (hx[pkI] / hm, hy[pkI] / hm, hzv[pkI] / hm)
        } else {
            let ref: (Double, Double, Double) = abs(eg.0) < 0.8 ? (1.0, 0.0, 0.0) : (0.0, 1.0, 0.0)
            let d = ref.0 * eg.0 + ref.1 * eg.1 + ref.2 * eg.2
            let ox = ref.0 - d * eg.0, oy = ref.1 - d * eg.1, oz = ref.2 - d * eg.2
            let om = max(1e-6, (ox * ox + oy * oy + oz * oz).squareRoot())
            eh1 = (ox / om, oy / om, oz / om)
        }
        let eh2 = (
            eg.1 * eh1.2 - eg.2 * eh1.1,
            eg.2 * eh1.0 - eg.0 * eh1.2,
            eg.0 * eh1.1 - eg.1 * eh1.0
        )

        let aPar = (0..<n).map { dx[$0] * eg.0 + dy[$0] * eg.1 + dz[$0] * eg.2 }
        let aH1 = (0..<n).map { dx[$0] * eh1.0 + dy[$0] * eh1.1 + dz[$0] * eh1.2 }
        let aH2 = (0..<n).map { dx[$0] * eh2.0 + dy[$0] * eh2.1 + dz[$0] * eh2.2 }

        let gxp = (gxDPS != nil && gxDPS!.count >= n) ? Array(gxDPS!.prefix(n)) : [Double](repeating: 0.0, count: n)
        let gyp = (gyDPS != nil && gyDPS!.count >= n) ? Array(gyDPS!.prefix(n)) : [Double](repeating: 0.0, count: n)
        let gzp = (gzDPS != nil && gzDPS!.count >= n) ? Array(gzDPS!.prefix(n)) : [Double](repeating: 0.0, count: n)
        let gPar = (0..<n).map { gxp[$0] * eg.0 + gyp[$0] * eg.1 + gzp[$0] * eg.2 }
        let gH1 = (0..<n).map { gxp[$0] * eh1.0 + gyp[$0] * eh1.1 + gzp[$0] * eh1.2 }
        let gH2 = (0..<n).map { gxp[$0] * eh2.0 + gyp[$0] * eh2.1 + gzp[$0] * eh2.2 }

        var feats: [Double] = [gm, abs(eg.0), abs(eg.1), abs(eg.2)]
        let canAxes = [aPar, aH1, aH2, gPar, gH1, gH2]
        let energies = canAxes.map { Stats.mean($0.map { $0 * $0 }) }
        let totAE = max(1e-9, energies[0] + energies[1] + energies[2])
        let totGE = max(1e-6, energies[3] + energies[4] + energies[5])
        let secs = [0.3, 0.8, 1.5, 2.5]
        for idx in canAxes.indices {
            let arr = canAxes[idx]
            let e = energies[idx]
            feats.append(e / (idx < 3 ? totAE : totGE))
            feats.append(e.squareRoot())
            let srt = arr.sorted()
            feats.append(srt[min(n - 1, Int(0.9 * Double(n)))] - srt[Int(0.1 * Double(n))])
            for sec in secs {
                let lag = Int((sec * sampleRateHz).rounded())
                if n > lag && lag > 0 && e > 1e-9 {
                    let ac = (lag..<n).reduce(0.0) { $0 + arr[$1] * arr[$1 - lag] } / Double(n - lag)
                    feats.append(ac / e)
                } else {
                    feats.append(0.0)
                }
            }
        }

        let amag = (0..<n).map { (dx[$0] * dx[$0] + dy[$0] * dy[$0] + dz[$0] * dz[$0]).squareRoot() }
        let gmag = (0..<n).map { (gxp[$0] * gxp[$0] + gyp[$0] * gyp[$0] + gzp[$0] * gzp[$0]).squareRoot() }
        let bandRanges: [(Double, Double)] = [(0.15, 0.45), (0.45, 1.20), (1.20, 3.00)]
        for sig in [amag, aPar, gmag] {
            let m = Stats.mean(sig)
            let c = sig.map { $0 - m }
            var bands: [Double] = []
            for (fLo, fHi) in bandRanges {
                var pBand = 0.0
                for f in [fLo, 0.5 * (fLo + fHi), fHi] {
                    let w2 = 2.0 * (2.0 * Double.pi * f / sampleRateHz)
                    let csS = cos(w2), snS = sin(w2)
                    var cR = 1.0, sR = 0.0
                    var reV = 0.0, imV = 0.0
                    var i = 0
                    while i < n {
                        let ci = c[i]
                        reV += ci * cR
                        imV += ci * sR
                        let cNext = cR * csS - sR * snS
                        sR = cR * snS + sR * csS
                        cR = cNext
                        i += 2
                    }
                    pBand += reV * reV + imV * imV
                }
                bands.append(pBand)
            }
            let btot = max(1e-9, bands.reduce(0.0, +))
            feats.append(contentsOf: bands.map { $0 / btot })
        }
        let amMean = Stats.mean(amag)
        let amSd = Stats.mean(amag.map { ($0 - amMean) * ($0 - amMean) }).squareRoot()
        feats.append(amSd / max(1e-6, amMean))
        return feats
    }

    /// Split `vecs` into at most `k` contiguous, evenly sized groups.
    ///
    /// Deriving a stride as `vecs.count / k` over-produces groups whenever the sample
    /// count is not an exact multiple of `k` (9 samples with `k=4` yields 5 centroids),
    /// so per-class centroid cardinality silently exceeded the `kPerClass` contract.
    /// Partitioning into exactly `min(vecs.count, k)` groups bounds cardinality and is
    /// identical to the previous stride whenever `vecs.count` is a multiple of `k`.
    private static func balancedPartitions<T>(_ vecs: [T], k: Int) -> [[T]] {
        let n = vecs.count
        let m = min(n, max(1, k))
        guard m > 0 else { return [] }
        let base = n / m
        let rem = n % m
        var parts: [[T]] = []
        var start = 0
        for i in 0..<m {
            let size = base + (i < rem ? 1 : 0)
            if size <= 0 { continue }
            parts.append(Array(vecs[start..<min(n, start + size)]))
            start += size
        }
        return parts
    }

    static func fitCanonicalMultiCentroid(
        samplesByLabel: [String: [[Double]]],
        kPerClass: Int = 4
    ) -> (mu: [Double], sd: [Double], centroids: [String: [[Double]]]) {
        let allVecs = samplesByLabel.values.flatMap { $0 }
        guard let d = allVecs.first?.count, d > 0 else {
            return ([Double](repeating: 0.0, count: 56), [Double](repeating: 1.0, count: 56), [:])
        }
        let mu = (0..<d).map { i in Stats.mean(allVecs.map { $0[i] }) }
        let sd = (0..<d).map { i in max(1e-6, Stats.mean(allVecs.map { ($0[i] - mu[i]) * ($0[i] - mu[i]) }).squareRoot()) }
        var centroids: [String: [[Double]]] = [:]
        for cls in samplesByLabel.keys.sorted() {
            guard let vecs = samplesByLabel[cls], !vecs.isEmpty else { continue }
            let zn = vecs.map { v in l2Normalize((0..<d).map { (v[$0] - mu[$0]) / sd[$0] }) }
            var subs: [[Double]] = []
            for grp in balancedPartitions(zn, k: kPerClass) {
                if !grp.isEmpty {
                    let meanVec = (0..<d).map { j in Stats.mean(grp.map { $0[j] }) }
                    subs.append(l2Normalize(meanVec))
                }
            }
            if !subs.isEmpty { centroids[cls] = subs }
        }
        return (mu, sd, centroids)
    }

    static func scoreCanonicalMultiCentroid(
        feats: [Double],
        mu: [Double],
        sd: [Double],
        centroids: [String: [[Double]]],
        rejectSim: Double = 0.55,
        rejectMargin: Double = 0.02
    ) -> (label: String?, similarity: Double, margin: Double) {
        let d = mu.count
        guard !centroids.isEmpty, feats.count >= d else { return (nil, 0.0, 0.0) }
        let e = l2Normalize((0..<d).map { (feats[$0] - mu[$0]) / max(1e-6, sd[$0]) })
        let scored = centroids.map { cls, cts -> (String, Double) in
            let sim = cts.map { c in zip(e, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (cls, sim)
        }.sorted { $0.1 > $1.1 }
        let best = scored[0]
        let margin = best.1 - (scored.count > 1 ? scored[1].1 : 0.0)
        let accepted = best.1 >= rejectSim && margin >= rejectMargin
        return (accepted ? best.0 : nil, best.1, margin)
    }

    private static let canonical56DBundle: (mu: [Double], sd: [Double], centroids: [String: [[Double]]]) = {
        let specs: [(ExerciseKind, (Double, Double, Double, Double, Double, Double, Double))] = [
            (.shoulderPress,   (0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)),
            (.chestPress,      (0.25, 0.85, 0.35, 0.05, 0.05, 0.55, 22.0)),
            (.benchPress,      (0.15, 0.20, 0.92, 0.05, 0.05, 0.55, 22.0)),
            (.squat,           (0.20, 0.92, 0.20, 0.04, 0.30, 0.10, 8.0)),
            (.bicepCurl,       (0.18, 0.55, 0.72, 0.05, 0.25, 0.25, 130.0)),
            (.tricepExtension, (0.14, 0.80, 0.48, 0.08, 0.55, 0.20, 95.0)),
            (.deadlift,        (0.22, 0.88, 0.38, 0.05, 0.42, 0.26, 8.0)),
            (.lunge,           (0.16, 0.95, 0.18, 0.24, 0.48, 0.06, 10.0)),
            (.dumbbellRow,     (0.36, 0.68, 0.62, 0.45, 0.24, 0.18, 34.0)),
            (.lateralRaise,    (0.76, 0.54, 0.28, 0.55, 0.22, 0.08, 66.0)),
            (.pushUp,          (0.58, 0.18, 0.78, 0.08, 0.08, 0.48, 4.0)),
            (.pullUp,          (0.36, 0.90, 0.22, 0.12, 0.48, 0.08, 30.0)),
        ]
        var samplesByLabel: [String: [[Double]]] = [:]
        let hz = 50.0, n = 400
        let variations: [(Double, Double)] = [(0.32, -0.06), (0.40, 0.0), (0.50, 0.06), (0.60, 0.02)]
        for (kind, p) in specs {
            var vecs: [[Double]] = []
            for (repHz, tilt) in variations {
                let w = 2.0 * Double.pi * repHz
                let ct = cos(tilt), st = sin(tilt)
                var axL = [Double](), ayL = [Double](), azL = [Double]()
                var gxL = [Double](), gyL = [Double](), gzL = [Double]()
                axL.reserveCapacity(n); ayL.reserveCapacity(n); azL.reserveCapacity(n)
                gxL.reserveCapacity(n); gyL.reserveCapacity(n); gzL.reserveCapacity(n)
                for i in 0..<n {
                    let t = Double(i) / hz
                    let s = sin(w * t), c = cos(w * t)
                    let rx = p.0 + p.3 * s, ry = p.1 + p.4 * s, rz = p.2 + p.5 * s
                    axL.append(rx * ct - rz * st)
                    ayL.append(ry)
                    azL.append(rx * st + rz * ct)
                    gxL.append(p.6 * c); gyL.append(0.3 * p.6 * s); gzL.append(0.2 * p.6 * c)
                }
                vecs.append(embedCanonicalTemporal56D(ax: axL, ay: ayL, az: azL, gxDPS: gxL, gyDPS: gyL, gzDPS: gzL, sampleRateHz: hz))
            }
            samplesByLabel[kind.rawValue] = vecs
        }
        return fitCanonicalMultiCentroid(samplesByLabel: samplesByLabel, kPerClass: 4)
    }()

    static func classifyCanonicalShadow56D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> (exercise: ExerciseKind, confidence: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 20 else { return (.unknown, 0) }
        let feats = embedCanonicalTemporal56D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let bundle = canonical56DBundle
        let scored = scoreCanonicalMultiCentroid(
            feats: feats, mu: bundle.mu, sd: bundle.sd, centroids: bundle.centroids,
            rejectSim: 0.52, rejectMargin: 0.015
        )
        guard let label = scored.label, let kind = ExerciseKind(rawValue: label) else {
            return (.unknown, max(0.0, scored.similarity))
        }
        return (kind, min(0.99, max(0.0, scored.similarity)))
    }

    private static func canonicalInvariants9D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 10 else { return [Double](repeating: 0.0, count: 9) }
        let mx = Stats.mean(Array(ax.prefix(n))), my = Stats.mean(Array(ay.prefix(n))), mz = Stats.mean(Array(az.prefix(n)))
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)
        var dx = [Double](), dy = [Double](), dz = [Double]()
        var hx = [Double](), hy = [Double](), hzv = [Double]()
        dx.reserveCapacity(n); dy.reserveCapacity(n); dz.reserveCapacity(n)
        hx.reserveCapacity(n); hy.reserveCapacity(n); hzv.reserveCapacity(n)
        var pkI = 0, pkM = -1.0
        for i in 0..<n {
            let ux = ax[i] - mx, uy = ay[i] - my, uz = az[i] - mz
            dx.append(ux); dy.append(uy); dz.append(uz)
            let p = ux * eg.0 + uy * eg.1 + uz * eg.2
            let vx = ux - p * eg.0, vy = uy - p * eg.1, vz = uz - p * eg.2
            hx.append(vx); hy.append(vy); hzv.append(vz)
            let msq = vx * vx + vy * vy + vz * vz
            if msq > pkM { pkM = msq; pkI = i }
        }
        let hm = pkM.squareRoot()
        let eh1: (Double, Double, Double)
        if hm > 1e-4 {
            eh1 = (hx[pkI] / hm, hy[pkI] / hm, hzv[pkI] / hm)
        } else {
            let ref: (Double, Double, Double) = abs(eg.0) < 0.8 ? (1.0, 0.0, 0.0) : (0.0, 1.0, 0.0)
            let d = ref.0 * eg.0 + ref.1 * eg.1 + ref.2 * eg.2
            let ox = ref.0 - d * eg.0, oy = ref.1 - d * eg.1, oz = ref.2 - d * eg.2
            let om = max(1e-6, (ox * ox + oy * oy + oz * oz).squareRoot())
            eh1 = (ox / om, oy / om, oz / om)
        }
        let eh2 = (eg.1 * eh1.2 - eg.2 * eh1.1, eg.2 * eh1.0 - eg.0 * eh1.2, eg.0 * eh1.1 - eg.1 * eh1.0)
        let aPar = (0..<n).map { dx[$0] * eg.0 + dy[$0] * eg.1 + dz[$0] * eg.2 }
        let parRMS = max(1e-6, Stats.mean(aPar.map { $0 * $0 }).squareRoot())
        let skewPar = max(-3.0, min(3.0, Stats.mean(aPar.map { pow($0 / parRMS, 3) })))

        let alpha = min(0.05, 1.0 / max(10.0, 2.5 * sampleRateHz))
        var bx = ax[0], by = ay[0], bz = az[0]
        var cosGs = [Double](); cosGs.reserveCapacity(n)
        for i in 0..<n {
            bx = (1.0 - alpha) * bx + alpha * ax[i]; by = (1.0 - alpha) * by + alpha * ay[i]; bz = (1.0 - alpha) * bz + alpha * az[i]
            let bm = max(1e-6, (bx * bx + by * by + bz * bz).squareRoot())
            cosGs.append((bx * eg.0 + by * eg.1 + bz * eg.2) / bm)
        }
        cosGs.sort()
        let tiltSweep = min(2.0, cosGs[min(n - 1, Int(0.9 * Double(n)))] - cosGs[Int(0.1 * Double(n))])

        let stepD = max(1, Int((0.1 * sampleRateHz).rounded()))
        var jPar = 0.0, jTot = 1e-6
        if n > stepD {
            jPar = Stats.mean((stepD..<n).map { let d = aPar[$0] - aPar[$0 - stepD]; return d * d }).squareRoot()
            jTot = max(1e-6, Stats.mean((stepD..<n).map {
                let d0 = dx[$0] - dx[$0 - stepD], d1 = dy[$0] - dy[$0 - stepD], d2 = dz[$0] - dz[$0 - stepD]
                return d0 * d0 + d1 * d1 + d2 * d2
            }).squareRoot())
        }
        let amag = (0..<n).map { (dx[$0] * dx[$0] + dy[$0] * dy[$0] + dz[$0] * dz[$0]).squareRoot() }
        let halfRatio = min(3.0, Stats.mean((0..<n/2).map { amag[$0] * amag[$0] }) / max(1e-9, Stats.mean((n/2..<n).map { amag[$0] * amag[$0] })))

        let gxp = (gxDPS != nil && gxDPS!.count >= n) ? Array(gxDPS!.prefix(n)) : [Double](repeating: 0.0, count: n)
        let gyp = (gyDPS != nil && gyDPS!.count >= n) ? Array(gyDPS!.prefix(n)) : [Double](repeating: 0.0, count: n)
        let gzp = (gzDPS != nil && gzDPS!.count >= n) ? Array(gzDPS!.prefix(n)) : [Double](repeating: 0.0, count: n)
        let gTot = max(1e-6, Stats.mean((0..<n).map { gxp[$0]*gxp[$0] + gyp[$0]*gyp[$0] + gzp[$0]*gzp[$0] }))
        let gArcFrac = Stats.mean((0..<n).map {
            let h1 = gxp[$0]*eh1.0 + gyp[$0]*eh1.1 + gzp[$0]*eh1.2
            let h2 = gxp[$0]*eh2.0 + gyp[$0]*eh2.1 + gzp[$0]*eh2.2
            return h1 * h1 + h2 * h2
        }) / gTot
        let gParFrac = Stats.mean((0..<n).map {
            let gp = gxp[$0]*eg.0 + gyp[$0]*eg.1 + gzp[$0]*eg.2
            return gp * gp
        }) / gTot
        let totAE = max(1e-9, Stats.mean((0..<n).map { dx[$0]*dx[$0] + dy[$0]*dy[$0] + dz[$0]*dz[$0] }))
        let linToRot = min(4.0, totAE.squareRoot() * 140.0 / max(1.0, gTot.squareRoot()))

        let aSrt = aPar.sorted()
        let posP = max(0.0, aSrt[min(n - 1, Int(0.95 * Double(n)))])
        let negP = abs(min(0.0, aSrt[Int(0.05 * Double(n))]))
        let impulseAsym = (posP - negP) / max(1e-6, posP + negP)
        let lag05 = Int((0.5 * sampleRateHz).rounded())
        let amac = (n > lag05 && lag05 > 0)
            ? (lag05..<n).reduce(0.0) { $0 + amag[$1] * amag[$1 - lag05] } / Double(n - lag05) / max(1e-9, Stats.mean(amag.map { $0 * $0 }))
            : 0.0
        return [skewPar, tiltSweep, jPar / jTot, halfRatio, gArcFrac, gParFrac, linToRot, impulseAsym, amac]
    }

    static func embedCanonicalHierarchical62D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let f56 = embedCanonicalTemporal56D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let inv9 = canonicalInvariants9D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        return [f56[0]] + Array(f56.dropFirst(4)) + inv9
    }

    private static func kinematicPCACycleInvariants16D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 12 else { return [Double](repeating: 0.0, count: 16) }
        let mx = Stats.mean(Array(ax.prefix(n))), my = Stats.mean(Array(ay.prefix(n))), mz = Stats.mean(Array(az.prefix(n)))
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)
        let dx = (0..<n).map { ax[$0] - mx }, dy = (0..<n).map { ay[$0] - my }, dz = (0..<n).map { az[$0] - mz }
        let cxx = Stats.mean(dx.map { $0 * $0 }), cyy = Stats.mean(dy.map { $0 * $0 }), czz = Stats.mean(dz.map { $0 * $0 })
        let cxy = Stats.mean((0..<n).map { dx[$0] * dy[$0] }), cxz = Stats.mean((0..<n).map { dx[$0] * dz[$0] }), cyz = Stats.mean((0..<n).map { dy[$0] * dz[$0] })
        let trA = max(1e-9, cxx + cyy + czz)
        var ux = 1.0, uy = 0.5, uz = 0.25
        for _ in 0..<18 {
            let nx = cxx * ux + cxy * uy + cxz * uz, ny = cxy * ux + cyy * uy + cyz * uz, nz = cxz * ux + cyz * uy + czz * uz
            let nm = (nx * nx + ny * ny + nz * nz).squareRoot()
            if nm <= 1e-12 { break }
            ux = nx / nm; uy = ny / nm; uz = nz / nm
        }
        let lam1A = max(0.0, ux * (cxx * ux + cxy * uy + cxz * uz) + uy * (cxy * ux + cyy * uy + cyz * uz) + uz * (cxz * ux + cyz * uy + czz * uz))
        let u1GravAlign = abs(ux * eg.0 + uy * eg.1 + uz * eg.2)
        let flipU1 = (u1GravAlign > 0.25 && (ux * eg.0 + uy * eg.1 + uz * eg.2) < 0.0) ? -1.0 : 1.0
        let rho = exp(-1.0 / (0.65 * sampleRateHz)), scv = (1.0 / sampleRateHz) * 6.0
        var vel = [Double](), vPar = [Double](); vel.reserveCapacity(n); vPar.reserveCapacity(n)
        var va = 0.0, vp = 0.0
        var aPar = [Double](); aPar.reserveCapacity(n)
        for i in 0..<n {
            let u1v = flipU1 * (dx[i] * ux + dy[i] * uy + dz[i] * uz)
            let apv = dx[i] * eg.0 + dy[i] * eg.1 + dz[i] * eg.2
            aPar.append(apv)
            va = rho * va + u1v * scv; vel.append(va)
            vp = rho * vp + apv * scv; vPar.append(vp)
        }
        let vs = vel.sorted()
        let velAsym = (vs[min(n - 1, Int(0.9 * Double(n)))] - vs[n / 2]) / max(1e-6, vs[min(n - 1, Int(0.9 * Double(n)))] - vs[Int(0.1 * Double(n))])
        let parVelRMS = Stats.mean(vPar.map { $0 * $0 }).squareRoot()
        let totVelRMS = max(1e-6, Stats.mean(vel.map { $0 * $0 }).squareRoot())

        let dtJ = max(1, Int((0.08 * sampleRateHz).rounded()))
        let amag = (0..<n).map { (dx[$0] * dx[$0] + dy[$0] * dy[$0] + dz[$0] * dz[$0]).squareRoot() }
        var jerkP95 = 0.0, jerkPar = 0.0
        if n > dtJ {
            let jerks = (dtJ..<n).map { abs(amag[$0] - amag[$0 - dtJ]) }.sorted()
            jerkP95 = jerks[min(jerks.count - 1, Int(0.95 * Double(jerks.count)))] / max(1e-6, Stats.mean(amag))
            jerkPar = Stats.mean((dtJ..<n).map { let d = aPar[$0] - aPar[$0 - dtJ]; return d * d }).squareRoot() / max(1e-6, trA.squareRoot())
        }
        let parRMS = max(1e-6, Stats.mean(aPar.map { $0 * $0 }).squareRoot())
        let negP = abs(aPar.min() ?? 0.0) / parRMS, posP = (aPar.max() ?? 0.0) / parRMS
        let dipDrive = min(3.0, (negP * posP) / max(1e-6, negP + posP))
        let rawMag = (0..<n).map { (ax[$0] * ax[$0] + ay[$0] * ay[$0] + az[$0] * az[$0]).squareRoot() }
        let rmsSrt = rawMag.sorted()
        let amagIQR = (rmsSrt[min(n - 1, Int(0.90 * Double(n)))] - rmsSrt[Int(0.10 * Double(n))]) / max(1e-6, Stats.mean(rawMag))

        var gPlanarity = 0.0, g1Grav = 0.0, g1U1 = 0.0, gParIQR = 0.0, gP95Med = 0.0
        if let gxp = gxDPS, let gyp = gyDPS, let gzp = gzDPS, min(gxp.count, min(gyp.count, gzp.count)) >= n {
            let gxx = Stats.mean((0..<n).map { gxp[$0] * gxp[$0] }), gyy = Stats.mean((0..<n).map { gyp[$0] * gyp[$0] }), gzz = Stats.mean((0..<n).map { gzp[$0] * gzp[$0] })
            let trG = gxx + gyy + gzz
            if trG > 1e-4 {
                let gxy = Stats.mean((0..<n).map { gxp[$0] * gyp[$0] }), gxz = Stats.mean((0..<n).map { gxp[$0] * gzp[$0] }), gyz = Stats.mean((0..<n).map { gyp[$0] * gzp[$0] })
                var vxg = 1.0, vyg = 0.5, vzg = 0.25
                for _ in 0..<18 {
                    let nx = gxx * vxg + gxy * vyg + gxz * vzg, ny = gxy * vxg + gyy * vyg + gyz * vzg, nz = gxz * vxg + gyz * vyg + gzz * vzg
                    let nm = (nx * nx + ny * ny + nz * nz).squareRoot()
                    if nm <= 1e-12 { break }
                    vxg = nx / nm; vyg = ny / nm; vzg = nz / nm
                }
                let lam1G = max(0.0, vxg * (gxx * vxg + gxy * vyg + gxz * vzg) + vyg * (gxy * vxg + gyy * vyg + gyz * vzg) + vzg * (gxz * vxg + gyz * vyg + gzz * vzg))
                gPlanarity = lam1G / trG
                g1Grav = abs(vxg * eg.0 + vyg * eg.1 + vzg * eg.2)
                g1U1 = abs(vxg * ux + vyg * uy + vzg * uz)
                let gpS = (0..<n).map { gxp[$0] * eg.0 + gyp[$0] * eg.1 + gzp[$0] * eg.2 }.sorted()
                gParIQR = (gpS[min(n - 1, Int(0.9 * Double(n)))] - gpS[Int(0.1 * Double(n))]) / max(1.0, trG.squareRoot())
                let gmagS = (0..<n).map { (gxp[$0] * gxp[$0] + gyp[$0] * gyp[$0] + gzp[$0] * gzp[$0]).squareRoot() }.sorted()
                gP95Med = min(6.0, gmagS[min(n - 1, Int(0.95 * Double(n)))] / max(1.0, gmagS[n / 2]))
            }
        }
        let wBox = max(5, Int((1.0 * sampleRateHz).rounded()))
        var psX = [Double](repeating: 0.0, count: n + 1), psY = [Double](repeating: 0.0, count: n + 1), psZ = [Double](repeating: 0.0, count: n + 1)
        for i in 0..<n { psX[i + 1] = psX[i] + ax[i]; psY[i + 1] = psY[i] + ay[i]; psZ[i + 1] = psZ[i] + az[i] }
        let bx = trailingWindowMeans(prefix: psX, count: n, width: wBox)
        let by = trailingWindowMeans(prefix: psY, count: n, width: wBox)
        let bz = trailingWindowMeans(prefix: psZ, count: n, width: wBox)
        let mbx = Stats.mean(bx), mby = Stats.mean(by), mbz = Stats.mean(bz)
        let squaredDeviations: [Double] = (0..<n).map { i in
            let dx: Double = bx[i] - mbx
            let dy: Double = by[i] - mby
            let dz: Double = bz[i] - mbz
            return dx * dx + dy * dy + dz * dz
        }
        let varB: Double = Stats.mean(squaredDeviations)
        let tiltStd = min(1.0, varB.squareRoot())

        let step10 = max(1, Int((sampleRateHz / 10.0).rounded()))
        var s10: [Double] = []; var si = 0
        while si < n { s10.append(vel[si]); si += step10 }
        var cycleHz = 0.0
        if s10.count >= 40 {
            let m10: Double = Stats.mean(s10)
            let c10: [Double] = s10.map { $0 - m10 }
            let e10: Double = c10.reduce(0.0) { $0 + $1 * $1 }
            if e10 > 1e-9 {
                let maxL = min(55, c10.count / 2 - 1)
                let ac: [Double] = (0...maxL).map { lag -> Double in
                    if lag == 0 { return 1.0 }
                    var sum: Double = 0.0
                    for i in lag..<c10.count {
                        sum += c10[i] * c10[i - lag]
                    }
                    return sum / e10
                }
                let pks: [Int] = (10..<maxL).filter { i in
                    let current: Double = ac[i]
                    return current >= ac[i - 1] && current >= ac[i + 1] && current >= 0.20
                }
                if let bl = pks.max(by: { ac[$0] < ac[$1] }) { cycleHz = 10.0 / Double(bl) }
            }
        }
        return [lam1A / trA, u1GravAlign, velAsym, min(2.0, parVelRMS / totVelRMS),
                jerkP95, jerkPar, dipDrive, amagIQR,
                gPlanarity, g1Grav, g1U1, gParIQR,
                gP95Med, tiltStd, cycleHz, min(3.0, parVelRMS)]
    }

    // Preserve the causal prefix-sum window and its clipped initial denominator.
    private static func trailingWindowMeans(prefix: [Double], count: Int, width: Int) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let end: Int = i + 1
            let start: Int = max(0, end - width)
            let denominator: Double = Double(min(width, end))
            let windowSum: Double = prefix[end] - prefix[start]
            result.append(windowSum / denominator)
        }
        return result
    }

    static func embedCanonicalHierarchical78D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        embedCanonicalHierarchical62D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
            + kinematicPCACycleInvariants16D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
    }

    static func embedHybrid81D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        embedHybrid65D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
            + kinematicPCACycleInvariants16D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
    }

    static func embedHybrid65D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let f56 = embedCanonicalTemporal56D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let inv9 = canonicalInvariants9D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        return f56 + inv9
    }

    static func scoreHierarchicalModel(
        feats: [Double],
        mu: [Double],
        sd: [Double],
        centroids: [String: [[Double]]],
        familyByLabel: [String: String],
        rejectSim: Double = 0.45,
        rejectMargin: Double = 0.02
    ) -> (family: String?, label: String?, familySim: Double, exactSim: Double) {
        let d = mu.count
        guard !centroids.isEmpty, feats.count >= d else { return (nil, nil, 0.0, 0.0) }
        let e = l2Normalize((0..<d).map { (feats[$0] - mu[$0]) / max(1e-6, sd[$0]) })
        let exScores = centroids.map { cls, cts -> (String, Double) in
            let s = cts.map { c in zip(e, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (cls, s)
        }.sorted { $0.1 > $1.1 }
        var famScores: [String: Double] = [:]
        for (cls, sc) in exScores {
            let fam = familyByLabel[cls] ?? "unknown"
            if famScores[fam] == nil || sc > famScores[fam]! { famScores[fam] = sc }
        }
        let rankedFams = famScores.sorted { $0.value > $1.value }
        let topFam = rankedFams[0]
        let inFam = exScores.filter { familyByLabel[$0.0] == topFam.key }
        let bestEx = inFam[0]
        let margin = bestEx.1 - (inFam.count > 1 ? inFam[1].1 : 0.0)
        let famAccepted = topFam.value >= rejectSim
        let exAccepted = famAccepted && margin >= rejectMargin
        return (famAccepted ? topFam.key : nil, exAccepted ? bestEx.0 : nil, topFam.value, bestEx.1)
    }

    static func fitFisherCenteredMultiCentroid(
        samplesByLabel: [String: [[Double]]],
        kPerClass: Int = 4,
        floorW: Double = 0.45,
        capW: Double = 2.2,
        priorWVar: Double? = nil
    ) -> (mu: [Double], sd: [Double], fw: [Double], wg: [Double], centroids: [String: [[Double]]]) {
        // Keep floating-point reductions independent of Dictionary iteration order.
        let classOrder = samplesByLabel.keys.sorted().filter { !(samplesByLabel[$0]?.isEmpty ?? true) }
        let allVecs = classOrder.flatMap { samplesByLabel[$0] ?? [] }
        guard let d = allVecs.first?.count, d > 0 else {
            let z = [Double](repeating: 0.0, count: 65)
            let o = [Double](repeating: 1.0, count: 65)
            return (z, o, o, z, [:])
        }
        let mu = (0..<d).map { i in Stats.mean(allVecs.map { $0[i] }) }
        let sd = (0..<d).map { i in max(1e-6, Stats.mean(allVecs.map { ($0[i] - mu[i]) * ($0[i] - mu[i]) }).squareRoot()) }
        var zBy: [String: [[Double]]] = [:]
        for cls in classOrder {
            guard let vecs = samplesByLabel[cls] else { continue }
            zBy[cls] = vecs.map { v in (0..<d).map { (v[$0] - mu[$0]) / sd[$0] } }
        }
        let cMeans = zBy.mapValues { zs in (0..<d).map { i in Stats.mean(zs.map { $0[i] }) } }
        let zAll = classOrder.flatMap { zBy[$0] ?? [] }
        let gMean = (0..<d).map { i in Stats.mean(zAll.map { $0[i] }) }
        let nTot = Double(max(1, allVecs.count))
        let effPrior = priorWVar ?? max(0.20, min(1.0, 24.0 / nTot))
        var fw: [Double] = []; fw.reserveCapacity(d)
        for i in 0..<d {
            if sd[i] <= 1e-5 { fw.append(0.0); continue }
            var bVar = 0.0, wVar = 0.0
            for c in classOrder {
                guard let zs = zBy[c] else { continue }
                let cm = cMeans[c]![i]
                bVar += Double(zs.count) * (cm - gMean[i]) * (cm - gMean[i])
                for z in zs { wVar += (z[i] - cm) * (z[i] - cm) }
            }
            fw.append(min(capW, max(floorW, ((bVar / nTot) / ((wVar / nTot) + effPrior)).squareRoot())))
        }
        let wBy = zBy.mapValues { zs in zs.map { z in (0..<d).map { z[$0] * fw[$0] } } }
        let wAll = classOrder.flatMap { wBy[$0] ?? [] }
        let wg = (0..<d).map { i in Stats.mean(wAll.map { $0[i] }) }
        var centroids: [String: [[Double]]] = [:]
        for cls in classOrder {
            guard let ws = wBy[cls], !ws.isEmpty else { continue }
            let embs = ws.map { v in l2Normalize((0..<d).map { v[$0] - wg[$0] }) }
            var subs: [[Double]] = []
            for grp in balancedPartitions(embs, k: kPerClass) {
                if !grp.isEmpty {
                    subs.append(l2Normalize((0..<d).map { j in Stats.mean(grp.map { $0[j] }) }))
                }
            }
            if !subs.isEmpty { centroids[cls] = subs }
        }
        return (mu, sd, fw, wg, centroids)
    }

    static func scoreFisherCenteredMultiCentroid(
        feats: [Double],
        mu: [Double],
        sd: [Double],
        fw: [Double],
        wg: [Double],
        centroids: [String: [[Double]]],
        rejectSim: Double = 0.25,
        rejectMargin: Double = 0.02,
        maxZRadius: Double? = nil
    ) -> (label: String?, similarity: Double, margin: Double) {
        let d = mu.count
        guard !centroids.isEmpty, feats.count >= d else { return (nil, 0.0, 0.0) }
        let e = l2Normalize((0..<d).map { ((feats[$0] - mu[$0]) / max(1e-6, sd[$0])) * fw[$0] - wg[$0] })
        let scored = centroids.map { cls, cts -> (String, Double) in
            let s = cts.map { c in zip(e, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (cls, s)
        }.sorted { $0.1 > $1.1 }
        let best = scored[0]
        let margin = best.1 - (scored.count > 1 ? scored[1].1 : 0.0)
        var zOK = true
        if let maxZ = maxZRadius {
            let activeSq = (0..<d).compactMap { i -> Double? in
                guard fw[i] > 0 else { return nil }
                let z = (feats[i] - mu[i]) / max(1e-6, sd[i])
                return z * z
            }
            if !activeSq.isEmpty && Stats.mean(activeSq).squareRoot() > maxZ { zOK = false }
        }
        let accepted = best.1 >= rejectSim && margin >= rejectMargin && zOK
        return (accepted ? best.0 : nil, best.1, margin)
    }

    private static let hybrid65DBundle: (mu: [Double], sd: [Double], fw: [Double], wg: [Double], centroids: [String: [[Double]]]) = {
        let specs: [(ExerciseKind, (Double, Double, Double, Double, Double, Double, Double))] = [
            (.shoulderPress,   (0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)),
            (.chestPress,      (0.25, 0.85, 0.35, 0.05, 0.05, 0.55, 22.0)),
            (.benchPress,      (0.15, 0.20, 0.92, 0.05, 0.05, 0.55, 22.0)),
            (.squat,           (0.20, 0.92, 0.20, 0.04, 0.30, 0.10, 8.0)),
            (.bicepCurl,       (0.18, 0.55, 0.72, 0.05, 0.25, 0.25, 130.0)),
            (.tricepExtension, (0.14, 0.80, 0.48, 0.08, 0.55, 0.20, 95.0)),
            (.deadlift,        (0.22, 0.88, 0.38, 0.05, 0.42, 0.26, 8.0)),
            (.lunge,           (0.16, 0.95, 0.18, 0.24, 0.48, 0.06, 10.0)),
            (.dumbbellRow,     (0.36, 0.68, 0.62, 0.45, 0.24, 0.18, 34.0)),
            (.lateralRaise,    (0.76, 0.54, 0.28, 0.55, 0.22, 0.08, 66.0)),
            (.pushUp,          (0.58, 0.18, 0.78, 0.08, 0.08, 0.48, 4.0)),
            (.pullUp,          (0.36, 0.90, 0.22, 0.12, 0.48, 0.08, 30.0)),
        ]
        var samplesByLabel: [String: [[Double]]] = [:]
        let hz = 50.0, n = 400
        let variations: [(Double, Double)] = [(0.32, -0.06), (0.40, 0.0), (0.50, 0.06), (0.60, 0.02)]
        for (kind, p) in specs {
            var vecs: [[Double]] = []
            for (repHz, tilt) in variations {
                let w = 2.0 * Double.pi * repHz
                let ct = cos(tilt), st = sin(tilt)
                var axL = [Double](), ayL = [Double](), azL = [Double]()
                var gxL = [Double](), gyL = [Double](), gzL = [Double]()
                for i in 0..<n {
                    let t = Double(i) / hz, s = sin(w * t), c = cos(w * t)
                    let rx = p.0 + p.3 * s, ry = p.1 + p.4 * s, rz = p.2 + p.5 * s
                    axL.append(rx * ct - rz * st); ayL.append(ry); azL.append(rx * st + rz * ct)
                    gxL.append(p.6 * c); gyL.append(0.3 * p.6 * s); gzL.append(0.2 * p.6 * c)
                }
                vecs.append(embedHybrid65D(ax: axL, ay: ayL, az: azL, gxDPS: gxL, gyDPS: gyL, gzDPS: gzL, sampleRateHz: hz))
            }
            samplesByLabel[kind.rawValue] = vecs
        }
        return fitFisherCenteredMultiCentroid(samplesByLabel: samplesByLabel, kPerClass: 4)
    }()

    static func classifyHierarchicalShadow65D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> (family: ExerciseFamily, exercise: ExerciseKind, confidence: Double) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 20 else { return (.unknown, .unknown, 0) }
        let feats = embedHybrid65D(ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz)
        let b = hybrid65DBundle
        let d = b.mu.count
        let e = l2Normalize((0..<d).map { ((feats[$0] - b.mu[$0]) / max(1e-6, b.sd[$0])) * b.fw[$0] - b.wg[$0] })
        let exScores = b.centroids.map { cls, cts -> (String, Double) in
            let s = cts.map { c in zip(e, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (cls, s)
        }.sorted { $0.1 > $1.1 }
        let famMap = Dictionary(uniqueKeysWithValues: ExerciseKind.allCases.filter { $0 != .unknown }.map { ($0.rawValue, $0.family.rawValue) })
        var famScores: [String: Double] = [:]
        for (cls, sc) in exScores {
            let fm = famMap[cls] ?? "unknown"
            if famScores[fm] == nil || sc > famScores[fm]! { famScores[fm] = sc }
        }
        let topFam = famScores.sorted { $0.value > $1.value }[0]
        let inFam = exScores.filter { famMap[$0.0] == topFam.key }
        let best = inFam[0]
        let margin = best.1 - (inFam.count > 1 ? inFam[1].1 : 0.0)
        let fam = topFam.value >= 0.30 ? (ExerciseFamily(rawValue: topFam.key) ?? .unknown) : .unknown
        let ex = (fam != .unknown && margin >= 0.015) ? (ExerciseKind(rawValue: best.0) ?? .unknown) : .unknown
        return (fam, ex, min(0.99, max(0.0, ex == .unknown ? topFam.value : best.1)))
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

    private static func detectRepEventsInternal(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75,
        exerciseHint: ExerciseKind? = nil
    ) -> (reps: [Double], partialRejected: Int, events: [RepEvent]) {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= max(10, Int(sampleRateHz)) else { return ([], 0, []) }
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
        var rawLin: [Double] = []
        let chunk = max(10, Int((2.0 * sampleRateHz).rounded()))
        if exerciseHint != nil {
            var domK = (stds[0] >= stds[1] && stds[0] >= stds[2]) ? 0 : (stds[1] >= stds[2] ? 1 : 2)
            if !useRotational {
                var cVars: [[Double]] = [[], [], []]
                var base = 0
                while base < n {
                    let end = min(n, base + chunk)
                    if end - base >= max(5, chunk / 2) {
                        cVars[0].append(Stats.mean((base..<end).map { dx[$0] * dx[$0] }))
                        cVars[1].append(Stats.mean((base..<end).map { dy[$0] * dy[$0] }))
                        cVars[2].append(Stats.mean((base..<end).map { dz[$0] * dz[$0] }))
                    }
                    base = end
                }
                if cVars[domK].count >= 3 {
                    let medD = max(0.02, Stats.median(cVars[domK]))
                    if (cVars[domK].max() ?? 0.0) > 8.0 * medD {
                        let medE = cVars.map { Stats.median($0) }
                        domK = (medE[0] >= medE[1] && medE[0] >= medE[2]) ? 0 : (medE[1] >= medE[2] ? 1 : 2)
                    }
                }
            }
            rawLin = domK == 0 ? dx : (domK == 1 ? dy : dz)
        } else {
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
        var ps = [Double](repeating: 0.0, count: n + 1)
        for i in 0..<n { ps[i + 1] = ps[i] + raw[i] }
        var smooth: [Double] = trailingWindowMeans(prefix: ps, count: n, width: win)

        let step10 = max(1, Int((sampleRateHz / 10.0).rounded()))
        var s10: [Double] = []
        var si = 0
        while si < n { s10.append(smooth[si]); si += step10 }
        var minGapS = useRotational ? 0.85 : max(minPeriodS, exerciseHint != nil ? 1.00 : minPeriodS)
        if s10.count >= 50 && !useRotational {
            let m10 = Stats.mean(s10)
            let c10 = s10.map { $0 - m10 }
            let e10 = c10.reduce(0.0) { $0 + $1 * $1 }
            if e10 > 1e-9 {
                let maxLag = min(56, c10.count / 2)
                var acf: [Int: Double] = [:]
                for lag in 8...maxLag {
                    acf[lag] = (lag..<c10.count).reduce(0.0) { $0 + c10[$1] * c10[$1 - lag] } / e10
                }
                let locPks = (10..<maxLag).filter { l in
                    (acf[l] ?? 0) >= (acf[l - 1] ?? 0) && (acf[l] ?? 0) >= (acf[l + 1] ?? 0)
                }
                let candLags = locPks.isEmpty ? Array(10..<maxLag) : locPks
                if var bestLag = candLags.max(by: { (acf[$0] ?? -1) < (acf[$1] ?? -1) }) {
                    let bestVal = acf[bestLag] ?? 0.0
                    if bestLag < 16 {
                        let dbl = bestLag * 2
                        for candD in [dbl - 1, dbl, dbl + 1] {
                            if let v = acf[candD], v > 1.05 * max(0.0, bestVal), v >= 0.25 {
                                bestLag = candD
                                break
                            }
                        }
                    }
                    if (acf[bestLag] ?? 0.0) >= 0.25 {
                        let estPeriodS = Double(bestLag) / 10.0
                        minGapS = max(minGapS, 0.85 * estPeriodS)
                        if estPeriodS > 2.8 {
                            let rhoSlow = exp(-1.0 / (0.85 * sampleRateHz))
                            var velSlow = [Double](); velSlow.reserveCapacity(n)
                            var vAcc = 0.0
                            let scaleV = (1.0 / sampleRateHz) * 6.0
                            for a in rawLin { vAcc = rhoSlow * vAcc + a * scaleV; velSlow.append(vAcc) }
                            var psSl = [Double](repeating: 0.0, count: n + 1)
                            for i in 0..<n { psSl[i + 1] = psSl[i] + velSlow[i] }
                            smooth = trailingWindowMeans(prefix: psSl, count: n, width: win)
                        }
                    }
                }
            }
        }
        let srt = smooth.sorted()
        let p90: Double = srt[min(n - 1, Int(0.90 * Double(n)))]
        let p10: Double = srt[Int(0.10 * Double(n))]
        let p98: Double = srt[min(n - 1, Int(0.98 * Double(n)))]
        let p02: Double = srt[Int(0.02 * Double(n))]
        let dynRange: Double = max(p90 - p10, 0.65 * (p98 - p02))
        guard dynRange >= 0.05 else { return ([], 0, []) }
        let effProm = max(minProminence, 0.28 * dynRange)
        let minGap = max(2, Int((minGapS * sampleRateHz).rounded()))
        var cands: [RepEvent] = []
        var lookingForPeak = true
        var curMin = smooth[0], curMax = smooth[0]
        var minIdx = 0, maxIdx = 0
        var lastRep = -minGap
        for i in 1..<n {
            let v = smooth[i]
            if lookingForPeak {
                if v > curMax { curMax = v; maxIdx = i }
                if v < curMin { curMin = v; minIdx = i }
                let rom = curMax - curMin
                if rom >= effProm && curMax - v >= effProm * 0.40 && (i - lastRep) >= minGap {
                    let onsetI = min(minIdx, maxIdx)
                    let peakI = maxIdx > onsetI ? maxIdx : min(i - 1, onsetI + 1)
                    let returnS = Double(i) / sampleRateHz
                    cands.append(RepEvent(
                        onsetS: Double(onsetI) / sampleRateHz,
                        peakS: Double(peakI) / sampleRateHz,
                        returnS: returnS,
                        completionS: returnS,
                        rom: rom,
                        confidence: min(0.99, rom / max(1e-6, dynRange))
                    ))
                    lastRep = i; lookingForPeak = false; curMin = v; minIdx = i
                }
            } else {
                if v < curMin { curMin = v; minIdx = i }
                if v > curMax { curMax = v; maxIdx = i }
                if v - curMin >= effProm * 0.40 {
                    if !cands.isEmpty {
                        let prev = cands[cands.count - 1]
                        cands[cands.count - 1] = RepEvent(
                            onsetS: prev.onsetS,
                            peakS: prev.peakS,
                            returnS: prev.returnS,
                            completionS: max(prev.returnS, Double(minIdx) / sampleRateHz),
                            rom: prev.rom,
                            confidence: prev.confidence
                        )
                    }
                    lookingForPeak = true; curMax = v; maxIdx = i
                }
            }
        }
        if lookingForPeak, (curMax - curMin) >= effProm, (curMax - smooth[n - 1]) >= effProm * 0.15, (n - 1 - lastRep) >= minGap {
            let onsetI = min(minIdx, maxIdx)
            let peakI = maxIdx > onsetI ? maxIdx : max(onsetI, n - 1)
            let endS = Double(n - 1) / sampleRateHz
            let rom = curMax - curMin
            cands.append(RepEvent(
                onsetS: Double(onsetI) / sampleRateHz,
                peakS: Double(peakI) / sampleRateHz,
                returnS: endS,
                completionS: endS,
                rom: rom,
                confidence: min(0.99, rom / max(1e-6, dynRange))
            ))
        }
        var nmsCands: [RepEvent] = []
        let minSepS = 0.85 * minGapS
        for ev in cands {
            if let last = nmsCands.last, (ev.returnS - last.returnS) < minSepS {
                if ev.rom > last.rom { nmsCands[nmsCands.count - 1] = ev }
            } else {
                nmsCands.append(ev)
            }
        }
        guard nmsCands.count > 2 else { return (nmsCands.map { $0.returnS }, 0, nmsCands) }
        let sortedRoms = nmsCands.map(\.rom).sorted()
        let upper = Array(sortedRoms.dropFirst(sortedRoms.count / 2))
        let medAll = Stats.median(sortedRoms)
        let refRom = upper.isEmpty ? (sortedRoms.last ?? 0) : min(Stats.median(upper), 1.45 * medAll)
        let floor: Double
        if exerciseHint == .squat || exerciseHint == .deadlift {
            floor = max(effProm * 0.85, 0.50 * refRom)
        } else if exerciseHint == .bicepCurl || exerciseHint == .tricepExtension {
            floor = max(effProm * 0.85, 0.45 * refRom)
        } else {
            floor = max(effProm * 0.85, 0.42 * refRom)
        }
        let keptEvents: [RepEvent] = nmsCands.filter { $0.rom >= floor }
        let returnTimes: [Double] = keptEvents.map { event in event.returnS }
        return (returnTimes, nmsCands.count - keptEvents.count, keptEvents)
    }

    private static func countRepsDetailed(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75,
        exerciseHint: ExerciseKind? = nil
    ) -> (reps: [Double], partialRejected: Int) {
        let out = detectRepEventsInternal(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS,
            sampleRateHz: sampleRateHz, minProminence: minProminence, minPeriodS: minPeriodS,
            exerciseHint: exerciseHint
        )
        return (out.reps, out.partialRejected)
    }

    static func detectRepEvents(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        minProminence: Double = 0.09,
        minPeriodS: Double = 0.75,
        exerciseHint: ExerciseKind? = nil
    ) -> [RepEvent] {
        detectRepEventsInternal(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS,
            sampleRateHz: sampleRateHz, minProminence: minProminence, minPeriodS: minPeriodS,
            exerciseHint: exerciseHint
        ).events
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
        gxDPS rawGX: [Double]? = nil, gyDPS rawGY: [Double]? = nil, gzDPS rawGZ: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        startUnix: Double = 0.0,
        maxInterRepS: Double = 6.0,
        minRepsPerSet: Int = 3,
        source: String = "r21_primary_100hz",
        strictPeriodicGate: Bool = true
    ) -> Summary {
        guard ax.count == ay.count, ax.count == az.count else {
            return Summary(sets: [], rests: [], totalReps: 0)
        }
        // Never construct a range whose lower bound is past a short gyro
        // axis. Use the same three-axis route across the entire input.
        let fullGyro = [rawGX, rawGY, rawGZ].allSatisfy { ($0?.count ?? 0) >= ax.count }
        let gxDPS = fullGyro ? rawGX : nil
        let gyDPS = fullGyro ? rawGY : nil
        let gzDPS = fullGyro ? rawGZ : nil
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

        let activeClusters = splitClusters.filter { $0.count >= minRepsPerSet }
        var sets: [ExerciseSetSegment] = []
        var ownedSessTimes: [[Double]] = []
        for (idxCl, cl) in activeClusters.enumerated() {
            let i0 = max(0, Int(((cl[0] - 1.0) * sampleRateHz).rounded()))
            let i1 = min(ax.count, Int(((cl.last! + 0.5) * sampleRateHz).rounded()))
            let w0Pad = max(0, i0 - Int((1.5 * sampleRateHz).rounded()))
            let w1Pad = min(ax.count, i1 + Int((1.5 * sampleRateHz).rounded()))
            let gxS = gxDPS.map { Array($0[i0..<min($0.count, i1)]) }
            let gyS = gyDPS.map { Array($0[i0..<min($0.count, i1)]) }
            let gzS = gzDPS.map { Array($0[i0..<min($0.count, i1)]) }
            let segAx = Array(ax[i0..<i1]), segAy = Array(ay[i0..<i1]), segAz = Array(az[i0..<i1])

            // Stage A + Stage E fast periodic-set gate BEFORE running expensive legacy/shadow classifiers
            let qCheck = TitanActivityIntelligence.assessR21WindowQualityV2(
                ax: segAx, ay: segAy, az: segAz, gxDPS: gxS, gyDPS: gyS, gzDPS: gzS
            )
            let preStageE = TitanActivityIntelligence.countRepsPhysicsV2(
                ax: Array(ax[w0Pad..<w1Pad]), ay: Array(ay[w0Pad..<w1Pad]), az: Array(az[w0Pad..<w1Pad]),
                gxDPS: gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS: gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS: gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                hz: sampleRateHz,
                exerciseHint: nil
            )
            if strictPeriodicGate && (qCheck.ok || gxS != nil) {
                let preShortOK = cl.count >= minRepsPerSet && preStageE.count >= minRepsPerSet && preStageE.acf >= 0.55 && preStageE.ibiCV <= 0.30 && (preStageE.dynRMS >= 0.12 || preStageE.angROMDeg >= 22.0)
                if !preStageE.isPeriodicSet && !preShortOK {
                    continue
                }
            }

            let (ex, conf) = classifyWindow(ax: segAx, ay: segAy, az: segAz, gxDPS: gxS, gyDPS: gyS, gzDPS: gzS)
            let (shEx, shConf) = classifyShadow70D(ax: segAx, ay: segAy, az: segAz, gxDPS: gxS, gyDPS: gyS, gzDPS: gzS, sampleRateHz: sampleRateHz)
            let cc = detectRepEventsInternal(
                ax: Array(ax[w0Pad..<w1Pad]), ay: Array(ay[w0Pad..<w1Pad]), az: Array(az[w0Pad..<w1Pad]),
                gxDPS: gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS: gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS: gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                sampleRateHz: sampleRateHz, exerciseHint: ex
            )
            let (canEx, canConf) = classifyCanonicalShadow56D(ax: segAx, ay: segAy, az: segAz, gxDPS: gxS, gyDPS: gyS, gzDPS: gzS, sampleRateHz: sampleRateHz)
            let (hierFam, hierEx, hierConf) = classifyHierarchicalShadow65D(ax: segAx, ay: segAy, az: segAz, gxDPS: gxS, gyDPS: gyS, gzDPS: gzS, sampleRateHz: sampleRateHz)
            let winLoS = Double(i0) / sampleRateHz - 0.5
            let winHiS = Double(i1) / sampleRateHz + 0.5
            let sLo = idxCl > 0 ? max(winLoS, 0.5 * (activeClusters[idxCl - 1].last! + cl[0])) : winLoS
            let hasNext = (idxCl + 1) < activeClusters.count
            let sHi = hasNext ? min(winHiS, 0.5 * (cl.last! + activeClusters[idxCl + 1][0])) : winHiS
            let w0OffsetS = Double(w0Pad) / sampleRateHz
            let ccInSess = cc.reps.map { w0OffsetS + $0 }.filter { tSess in
                tSess >= sLo && (hasNext ? tSess < sHi : tSess <= sHi)
            }
            var ccEvsIn = cc.events.filter { ev in
                let tSess = w0OffsetS + ev.returnS
                return tSess >= sLo && (hasNext ? tSess < sHi : tSess <= sHi)
            }.map { ev in
                RepEvent(
                    onsetS: startUnix + max(0.0, w0OffsetS + ev.onsetS),
                    peakS: startUnix + max(0.0, w0OffsetS + ev.peakS),
                    returnS: startUnix + max(0.0, w0OffsetS + ev.returnS),
                    completionS: startUnix + max(0.0, w0OffsetS + ev.completionS),
                    rom: ev.rom,
                    confidence: ev.confidence
                )
            }
            let useCC = ccInSess.count >= minRepsPerSet && abs(ccInSess.count - cl.count) <= max(2, cl.count / 2)
            var currTimes = useCC ? ccInSess : cl
            if !sets.isEmpty && !ownedSessTimes[ownedSessTimes.count - 1].isEmpty && !currTimes.isEmpty {
                let prevCl = activeClusters[idxCl - 1]
                var prevTimes = ownedSessTimes[ownedSessTimes.count - 1]
                while !prevTimes.isEmpty && !currTimes.isEmpty && (currTimes[0] - prevTimes.last!) < 0.35 {
                    let prevLeaked = prevTimes.last! > prevCl.last! + 0.15 && prevTimes.count > prevCl.count
                    let currLeaked = currTimes[0] < cl[0] - 0.15 && currTimes.count > cl.count
                    let dropPrev = prevLeaked || (!currLeaked && abs(currTimes[0] - cl[0]) < abs(prevTimes.last! - prevCl.last!))
                    if dropPrev && prevTimes.count > 1 {
                        prevTimes.removeLast()
                        let prevSeg = sets[sets.count - 1]
                        let nPrev = prevTimes.count
                        sets[sets.count - 1] = ExerciseSetSegment(
                            startUnix: prevSeg.startUnix,
                            endUnix: prevSeg.endUnix,
                            exercise: prevSeg.exercise,
                            repCount: nPrev,
                            confidence: prevSeg.confidence,
                            source: prevSeg.source,
                            partialRepsRejected: prevSeg.partialRepsRejected,
                            shadow70DExercise: prevSeg.shadow70DExercise,
                            shadow70DConfidence: prevSeg.shadow70DConfidence,
                            shadowCanonicalExercise: prevSeg.shadowCanonicalExercise,
                            shadowCanonicalConfidence: prevSeg.shadowCanonicalConfidence,
                            shadowFamily: prevSeg.shadowFamily,
                            shadowHierarchicalExercise: prevSeg.shadowHierarchicalExercise,
                            shadowHierarchicalConfidence: prevSeg.shadowHierarchicalConfidence,
                            unilateralAlternating: prevSeg.unilateralAlternating,
                            observedSingleWristReps: nPrev,
                            inferredAlternatingTotalReps: prevSeg.unilateralAlternating ? (2 * nPrev) : nil,
                            repEvents: prevSeg.repEvents.isEmpty ? [] : Array(prevSeg.repEvents.dropLast())
                        )
                    } else if currTimes.count > 1 {
                        currTimes.removeFirst()
                        if useCC && !ccEvsIn.isEmpty {
                            ccEvsIn.removeFirst()
                        }
                    } else {
                        break
                    }
                }
                ownedSessTimes[ownedSessTimes.count - 1] = prevTimes
            }
            ownedSessTimes.append(currTimes)
            let repCnt = currTimes.count
            let rejCnt = max(idxCl == 0 ? detailed.partialRejected : 0, useCC ? cc.partialRejected : 0)
            var isAlt = false
            if useCC, ccEvsIn.count >= 3, (rotationalExercises.contains(ex) || hierFam == .rotationalIsolation) {
                let cycles = (1..<ccEvsIn.count).map { ccEvsIn[$0].returnS - ccEvsIn[$0 - 1].returnS }
                let acts = ccEvsIn.map {
                    min(max(0.1, $0.returnS - $0.onsetS), 2.5 * max(0.1, $0.returnS - $0.peakS))
                }
                let meanCycle = max(0.1, Stats.mean(cycles))
                let meanAct = Stats.mean(acts)
                let dwellS = max(0.0, meanCycle - meanAct)
                let duty = meanAct / meanCycle
                isAlt = duty < 0.55 && dwellS >= 0.85
            }

            var tV2Ex: String? = nil
            var tV2Conf: Double? = nil
            var tV2Cands: [TitanCandidate] = []
            if qCheck.ok, let bundle = TitanV2DefaultBundles.decoded {
                let gMod = (gxS != nil && gyS != nil && gzS != nil) ? bundle.gym6Axis : bundle.gymAccel
                if let mod = gMod {
                    let fv = TitanActivityIntelligence.extractGymFeaturesV2(
                        ax: segAx, ay: segAy, az: segAz, gxDPS: gxS, gyDPS: gyS, gzDPS: gzS,
                        sampleRateHz: sampleRateHz, orientationMode: .wristStandard
                    )
                    let pred = TitanActivityIntelligence.scoreForestV2(sample: fv, model: mod)
                    tV2Cands = pred.topCandidates
                    if let accLbl = pred.acceptedLabel {
                        tV2Ex = accLbl
                        tV2Conf = (pred.probability * 10000).rounded() / 10000
                    }
                }
            }
            let stageE = TitanActivityIntelligence.countRepsPhysicsV2(
                ax: Array(ax[w0Pad..<w1Pad]), ay: Array(ay[w0Pad..<w1Pad]), az: Array(az[w0Pad..<w1Pad]),
                gxDPS: gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS: gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS: gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                hz: sampleRateHz,
                exerciseHint: tV2Ex ?? ex.rawValue
            )
            if strictPeriodicGate && (qCheck.ok || gxS != nil) {
                let shortCoherentOK = repCnt >= minRepsPerSet && stageE.count >= minRepsPerSet && stageE.acf >= 0.55 && stageE.ibiCV <= 0.30 && (stageE.dynRMS >= 0.12 || stageE.angROMDeg >= 22.0)
                if !stageE.isPeriodicSet && !shortCoherentOK {
                    continue
                }
            }

            sets.append(ExerciseSetSegment(
                startUnix: startUnix + max(0, cl[0] - 1.0),
                endUnix: startUnix + cl.last!,
                exercise: ex, repCount: repCnt, confidence: conf, source: source,
                partialRepsRejected: rejCnt,
                shadow70DExercise: shEx,
                shadow70DConfidence: shConf,
                shadowCanonicalExercise: canEx,
                shadowCanonicalConfidence: canConf,
                shadowFamily: hierFam,
                shadowHierarchicalExercise: hierEx,
                shadowHierarchicalConfidence: hierConf,
                unilateralAlternating: isAlt,
                observedSingleWristReps: repCnt,
                inferredAlternatingTotalReps: isAlt ? (2 * repCnt) : nil,
                repEvents: useCC ? ccEvsIn : [],
                titanV2Exercise: tV2Ex,
                titanV2Confidence: tV2Conf,
                titanV2TopCandidates: tV2Cands,
                stageERepCount: stageE.count,
                stageEChannel: stageE.channel,
                stageEPeriodicSet: stageE.isPeriodicSet
            ))
        }
        var rests: [RestSegment] = []
        for i in sets.indices.dropFirst() {
            let currEnd = sets[i - 1].endUnix
            let nextStart = sets[i].startUnix
            let dur = nextStart - currEnd
            if dur >= 10.0 {
                var isTrueRest = true
                if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
                    let r0 = Int(((currEnd - startUnix) * sampleRateHz).rounded())
                    let r1 = Int(((nextStart - startUnix) * sampleRateHz).rounded())
                    if 0 <= r0 && r0 < r1 && r1 <= gx.count && r1 <= gy.count && r1 <= gz.count {
                        let gx2 = Stats.mean(gx[r0..<r1].map { $0 * $0 })
                        let gy2 = Stats.mean(gy[r0..<r1].map { $0 * $0 })
                        let gz2 = Stats.mean(gz[r0..<r1].map { $0 * $0 })
                        isTrueRest = (gx2 + gy2 + gz2).squareRoot() < 18.0
                    }
                }
                if isTrueRest {
                    rests.append(RestSegment(startUnix: currEnd, endUnix: nextStart, durationSeconds: dur))
                }
            }
        }
        return Summary(sets: sets, rests: rests, totalReps: sets.reduce(0) { $0 + $1.repCount })
    }

    /// Reconciles per-window rep timestamps into disjoint one-to-one set ownership using half-open midpoints and <0.35s jitter dedup.
    static func partitionAdjacentSetRepTimestamps(
        clusters: [[Double]],
        perSetDetectedTimes: [[Double]]
    ) -> [[Double]] {
        guard clusters.count == perSetDetectedTimes.count else { return perSetDetectedTimes }
        var owned: [[Double]] = []
        for (idx, cl) in clusters.enumerated() where !cl.isEmpty {
            let winLo = cl[0] - 1.5
            let winHi = cl.last! + 1.0
            let sLo = idx > 0 ? max(winLo, 0.5 * (clusters[idx - 1].last! + cl[0])) : winLo
            let hasNext = (idx + 1) < clusters.count
            let sHi = hasNext ? min(winHi, 0.5 * (cl.last! + clusters[idx + 1][0])) : winHi
            var curr = perSetDetectedTimes[idx].filter { t in
                t >= sLo && (hasNext ? t < sHi : t <= sHi)
            }
            if !owned.isEmpty && !owned[owned.count - 1].isEmpty && !curr.isEmpty {
                let prevCl = clusters[idx - 1]
                var prevTimes = owned[owned.count - 1]
                while !prevTimes.isEmpty && !curr.isEmpty && (curr[0] - prevTimes.last!) < 0.35 {
                    let prevLeaked = prevTimes.last! > prevCl.last! + 0.15 && prevTimes.count > prevCl.count
                    let currLeaked = curr[0] < cl[0] - 0.15 && curr.count > cl.count
                    let dropPrev = prevLeaked || (!currLeaked && abs(curr[0] - cl[0]) < abs(prevTimes.last! - prevCl.last!))
                    if dropPrev && prevTimes.count > 1 {
                        prevTimes.removeLast()
                    } else if curr.count > 1 {
                        curr.removeFirst()
                    } else {
                        break
                    }
                }
                owned[owned.count - 1] = prevTimes
            }
            owned.append(curr)
        }
        return owned
    }

    // MARK: - Lab V8 Stationary-Hand Features & Independent Biomechanical Hierarchy
    // Additive shadow-ready API matching whoop/gym_exercise_intelligence.py deterministically.

    enum BiomechanicalFamily: String, Codable, Equatable, CaseIterable {
        case horizontalPush = "horizontal_push"
        case verticalPush = "vertical_push"
        case horizontalPull = "horizontal_pull"
        case verticalPull = "vertical_pull"
        case elbowFlexionExtension = "elbow_flexion_extension"
        case shoulderIsolation = "shoulder_isolation"
        case lowerBodyCompound = "lower_body_compound"
        case isometricStatic = "isometric_static"
        case stationaryRest = "stationary_rest"
        case unknown
    }

    static func biomechanicalFamily(for kind: ExerciseKind) -> BiomechanicalFamily {
        switch kind {
        case .benchPress, .chestPress, .pushUp: return .horizontalPush
        case .shoulderPress: return .verticalPush
        case .dumbbellRow: return .horizontalPull
        case .pullUp: return .verticalPull
        case .bicepCurl, .tricepExtension: return .elbowFlexionExtension
        case .lateralRaise: return .shoulderIsolation
        case .squat, .deadlift, .lunge: return .lowerBodyCompound
        case .unknown: return .unknown
        }
    }

    enum StationaryHandState: String, Codable, Equatable, CaseIterable {
        case dynamicExercise = "dynamic_exercise"
        case lowAmpPeriodic = "low_amp_periodic"
        case isometricStaticHold = "isometric_static_hold"
        case stationaryRest = "stationary_rest"
        case unavailable
    }

    struct StationaryHandFeatures: Codable, Equatable {
        let dynRMSG: Double
        let p95DynG: Double
        let jerkRMSGPerS: Double
        let tiltStd: Double
        let pcaLinearity1D: Double
        let gyroRMSDPS: Double
        let gyroDispersionRatio: Double
        let microTremorRatio: Double
        let lowAmpACFPeak: Double
        let lowAmpPeriodS: Double
        let lowAmpSNR: Double
        let parPerpDiff: Double
        let u1GravAlign: Double
        let rotLinRatio: Double
        let hrDeltaBPM: Double?
        let hasGyro: Bool
        let hasUsableMotion: Bool

        var asVector: [Double] {
            // An unavailable window is not a zero-filled model observation.
            guard hasUsableMotion else { return [] }
            return [
                dynRMSG,
                p95DynG,
                jerkRMSGPerS,
                tiltStd,
                pcaLinearity1D,
                gyroRMSDPS / 140.0,
                min(6.0, gyroDispersionRatio),
                min(4.0, microTremorRatio),
                lowAmpACFPeak,
                lowAmpPeriodS / 4.5,
                min(8.0, lowAmpSNR),
                parPerpDiff,
                u1GravAlign,
                min(4.0, rotLinRatio),
            ]
        }
    }

    private static func goertzelBandPower(_ sig: [Double], hz: Double, fLo: Double, fHi: Double) -> Double {
        let n = sig.count
        guard n >= 12, fHi < 0.48 * hz, fHi > fLo else { return 0.0 }
        let m = Stats.mean(sig)
        var power = 0.0
        for k in 0..<4 {
            let f = fLo + (fHi - fLo) * (Double(k) / 3.0)
            let w = 2.0 * Double.pi * f / hz
            let coeff = 2.0 * cos(w)
            var s1 = 0.0
            var s2 = 0.0
            for v in sig {
                let s0 = (v - m) + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            power += s1 * s1 + s2 * s2 - coeff * s1 * s2
        }
        return max(0.0, power / (4.0 * Double(max(1, n))))
    }

    static func extractStationaryHandFeatures(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0,
        hrBPM: Double? = nil,
        restingHRBPM: Double? = nil
    ) -> StationaryHandFeatures {
        let rawHRDelta: Double? = (hrBPM != nil && restingHRBPM != nil) ? (hrBPM! - restingHRBPM!) : nil
        let hrDelta: Double? = rawHRDelta.flatMap { $0.isFinite ? $0 : nil }
        let n = min(ax.count, min(ay.count, az.count))
        let axes = [ax, ay, az]
        guard n >= 12, sampleRateHz.isFinite, sampleRateHz > 0.0,
              sampleRateHz < Double(Int.max),
              axes.allSatisfy({ $0.prefix(n).allSatisfy { $0.isFinite } }),
              axes.contains(where: { $0.prefix(n).contains { $0 != 0.0 } }) else {
            return StationaryHandFeatures(
                dynRMSG: 0, p95DynG: 0, jerkRMSGPerS: 0, tiltStd: 0, pcaLinearity1D: 0,
                gyroRMSDPS: 0, gyroDispersionRatio: 0, microTremorRatio: 0,
                lowAmpACFPeak: 0, lowAmpPeriodS: 0, lowAmpSNR: 0,
                parPerpDiff: 0, u1GravAlign: 0, rotLinRatio: 0,
                hrDeltaBPM: hrDelta, hasGyro: false, hasUsableMotion: false
            )
        }
        let mx = Stats.mean(Array(ax.prefix(n)))
        let my = Stats.mean(Array(ay.prefix(n)))
        let mz = Stats.mean(Array(az.prefix(n)))
        let gm = max(1e-6, (mx * mx + my * my + mz * mz).squareRoot())
        let eg = (mx / gm, my / gm, mz / gm)

        var dx = [Double](); dx.reserveCapacity(n)
        var dy = [Double](); dy.reserveCapacity(n)
        var dz = [Double](); dz.reserveCapacity(n)
        var mags = [Double](); mags.reserveCapacity(n)
        for i in 0..<n {
            let ux = ax[i] - mx, uy = ay[i] - my, uz = az[i] - mz
            dx.append(ux); dy.append(uy); dz.append(uz)
            mags.append((ux * ux + uy * uy + uz * uz).squareRoot())
        }
        let sortedMags = mags.sorted()
        let dynRMS = Stats.mean(sortedMags.map { $0 * $0 }).squareRoot()
        let p95Dyn = sortedMags[min(n - 1, Int(0.95 * Double(n)))]

        var jerkSq = [Double](); jerkSq.reserveCapacity(max(0, n - 1))
        for i in 1..<n {
            let jx = dx[i] - dx[i - 1], jy = dy[i] - dy[i - 1], jz = dz[i] - dz[i - 1]
            jerkSq.append(jx * jx + jy * jy + jz * jz)
        }
        let jerkRMS = Stats.mean(jerkSq).squareRoot() * sampleRateHz
        let noiseFloor = max(1e-4, Stats.median(jerkSq.map { $0.squareRoot() }) / 0.6745)
        let lowAmpSNR = min(20.0, dynRMS / noiseFloor)

        let wBox = max(4, Int((1.0 * sampleRateHz).rounded()))
        var psX = [Double](repeating: 0.0, count: n + 1)
        var psY = [Double](repeating: 0.0, count: n + 1)
        var psZ = [Double](repeating: 0.0, count: n + 1)
        for i in 0..<n {
            psX[i + 1] = psX[i] + ax[i]
            psY[i + 1] = psY[i] + ay[i]
            psZ[i + 1] = psZ[i] + az[i]
        }
        let bx = trailingWindowMeans(prefix: psX, count: n, width: wBox)
        let by = trailingWindowMeans(prefix: psY, count: n, width: wBox)
        let bz = trailingWindowMeans(prefix: psZ, count: n, width: wBox)
        var ubx = [Double](); ubx.reserveCapacity(n)
        var uby = [Double](); uby.reserveCapacity(n)
        var ubz = [Double](); ubz.reserveCapacity(n)
        for i in 0..<n {
            let bm = max(1e-6, (bx[i] * bx[i] + by[i] * by[i] + bz[i] * bz[i]).squareRoot())
            ubx.append(bx[i] / bm); uby.append(by[i] / bm); ubz.append(bz[i] / bm)
        }
        let mbx = Stats.mean(ubx), mby = Stats.mean(uby), mbz = Stats.mean(ubz)
        let tiltStd = Stats.mean((0..<n).map { i in
            let ex = ubx[i] - mbx, ey = uby[i] - mby, ez = ubz[i] - mbz
            return ex * ex + ey * ey + ez * ez
        }).squareRoot()

        let cxx = Stats.mean(dx.map { $0 * $0 })
        let cyy = Stats.mean(dy.map { $0 * $0 })
        let czz = Stats.mean(dz.map { $0 * $0 })
        let cxy = Stats.mean((0..<n).map { dx[$0] * dy[$0] })
        let cxz = Stats.mean((0..<n).map { dx[$0] * dz[$0] })
        let cyz = Stats.mean((0..<n).map { dy[$0] * dz[$0] })
        let trA = max(1e-9, cxx + cyy + czz)
        var ux = 1.0, uy = 0.5, uz = 0.25
        for _ in 0..<18 {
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
        let pcaLin = min(1.0, lam1 / trA)
        let u1Grav = abs(ux * eg.0 + uy * eg.1 + uz * eg.2)

        let parSq = Stats.mean((0..<n).map { i in
            let p = dx[i] * eg.0 + dy[i] * eg.1 + dz[i] * eg.2
            return p * p
        })
        let parFrac = parSq / trA
        let perpFrac = max(0.0, 1.0 - parFrac)
        let parPerpDiff = parFrac - perpFrac

        let amagRaw = (0..<n).map { (ax[$0] * ax[$0] + ay[$0] * ay[$0] + az[$0] * az[$0]).squareRoot() }
        let pHi = goertzelBandPower(amagRaw, hz: sampleRateHz, fLo: 3.0, fHi: min(8.0, 0.45 * sampleRateHz))
        let pLo = goertzelBandPower(amagRaw, hz: sampleRateHz, fLo: 0.2, fHi: 1.5)
        let tremorRatio = pLo > 1e-9 ? (pHi / pLo) : 0.0

        let u1Sig = (0..<n).map { dx[$0] * ux + dy[$0] * uy + dz[$0] * uz }
        let step = max(1, Int((sampleRateHz / 10.0).rounded()))
        var s10 = [Double]()
        var si = 0
        while si < n { s10.append(u1Sig[si]); si += step }
        var bestACF = 0.0
        var bestPer = 0.0
        if s10.count >= 30 {
            let m10 = Stats.mean(s10)
            let c10 = s10.map { $0 - m10 }
            let e10 = c10.reduce(0.0) { $0 + $1 * $1 }
            if e10 > 1e-9 {
                let maxLag = min(45, c10.count / 2)
                if maxLag >= 7 {
                    for lag in 7...maxLag {
                        var sum = 0.0
                        for i in lag..<c10.count { sum += c10[i] * c10[i - lag] }
                        let r = sum / e10
                        if r > bestACF {
                            bestACF = r
                            bestPer = Double(lag) / 10.0
                        }
                    }
                }
            }
        }

        let hasGyro: Bool
        if let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            hasGyro = [gx, gy, gz].allSatisfy { axis in
                axis.count >= n && axis.prefix(n).allSatisfy { $0.isFinite }
            }
        } else {
            hasGyro = false
        }
        var gyroRMS = 0.0
        var gyroDisp = 0.0
        if hasGyro, let gx = gxDPS, let gy = gyDPS, let gz = gzDPS {
            let gmags = (0..<n).map { (gx[$0] * gx[$0] + gy[$0] * gy[$0] + gz[$0] * gz[$0]).squareRoot() }.sorted()
            gyroRMS = Stats.mean(gmags.map { $0 * $0 }).squareRoot()
            let p10 = gmags[Int(0.10 * Double(n))]
            let p50 = gmags[n / 2]
            let p90 = gmags[min(n - 1, Int(0.90 * Double(n)))]
            gyroDisp = (p90 - p10) / max(1.0, p50)
        }
        let rotLin = hasGyro ? (gyroRMS / max(0.05, dynRMS * 140.0)) : 0.0

        return StationaryHandFeatures(
            dynRMSG: dynRMS, p95DynG: p95Dyn, jerkRMSGPerS: jerkRMS, tiltStd: tiltStd,
            pcaLinearity1D: pcaLin, gyroRMSDPS: gyroRMS, gyroDispersionRatio: gyroDisp,
            microTremorRatio: tremorRatio, lowAmpACFPeak: max(0.0, bestACF), lowAmpPeriodS: bestPer,
            lowAmpSNR: lowAmpSNR, parPerpDiff: parPerpDiff, u1GravAlign: u1Grav, rotLinRatio: rotLin,
            hrDeltaBPM: hrDelta, hasGyro: hasGyro, hasUsableMotion: true
        )
    }

    static func classifyStationaryVsRest(_ features: StationaryHandFeatures) -> StationaryHandState {
        guard features.hasUsableMotion else { return .unavailable }
        if features.dynRMSG >= 0.06 {
            return .dynamicExercise
        }
        if features.dynRMSG >= 0.025 && features.lowAmpACFPeak >= 0.50 && features.lowAmpSNR >= 2.2 {
            return .lowAmpPeriodic
        }
        if features.tiltStd < 0.08, let hrDelta = features.hrDeltaBPM, hrDelta >= 25.0 {
            return .isometricStaticHold
        }
        return .stationaryRest
    }

    static func countLowAmplitudeReps(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> Int {
        let f = extractStationaryHandFeatures(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz
        )
        guard f.hasUsableMotion, f.dynRMSG >= 0.025, f.dynRMSG < 0.06, f.lowAmpACFPeak >= 0.50, f.lowAmpSNR >= 2.2 else {
            return 0
        }
        let n = min(ax.count, min(ay.count, az.count))
        let mx = Stats.mean(Array(ax.prefix(n))), my = Stats.mean(Array(ay.prefix(n))), mz = Stats.mean(Array(az.prefix(n)))
        let dx = (0..<n).map { ax[$0] - mx }, dy = (0..<n).map { ay[$0] - my }, dz = (0..<n).map { az[$0] - mz }
        let vx = Stats.mean(dx.map { $0 * $0 }), vy = Stats.mean(dy.map { $0 * $0 }), vz = Stats.mean(dz.map { $0 * $0 })
        let sig = (vx >= vy && vx >= vz) ? dx : (vy >= vz ? dy : dz)
        let win = max(3, Int((0.28 * sampleRateHz).rounded()))
        var ps = [Double](repeating: 0.0, count: n + 1)
        for i in 0..<n { ps[i + 1] = ps[i] + sig[i] }
        let sm = trailingWindowMeans(prefix: ps, count: n, width: win)
        let srt = sm.sorted()
        let span = srt[min(n - 1, Int(0.95 * Double(n)))] - srt[Int(0.05 * Double(n))]
        guard span >= 0.035 else { return 0 }
        let minGap = max(
            Int((0.70 * sampleRateHz).rounded()),
            Int((0.60 * max(0.7, f.lowAmpPeriodS) * sampleRateHz).rounded())
        )
        let prom = 0.35 * span
        var peaks: [Int] = []
        var curMin = sm[0], curMax = sm[0]
        var lookingPeak = true
        var lastP = -minGap
        for i in 1..<n {
            let v = sm[i]
            if lookingPeak {
                if v > curMax { curMax = v }
                if v < curMin { curMin = v }
                if (curMax - curMin) >= prom && (curMax - v) >= 0.45 * prom && (i - lastP) >= minGap {
                    peaks.append(i)
                    lastP = i
                    lookingPeak = false
                    curMin = v
                }
            } else {
                if v < curMin { curMin = v }
                if v > curMax { curMax = v }
                if (v - curMin) >= 0.45 * prom {
                    lookingPeak = true
                    curMax = v
                }
            }
        }
        guard peaks.count >= 2 else { return 0 }
        let ibis = (1..<peaks.count).map { Double(peaks[$0] - peaks[$0 - 1]) / sampleRateHz }
        if ibis.count >= 2 {
            let meanI = Stats.mean(ibis)
            let cv = Stats.mean(ibis.map { ($0 - meanI) * ($0 - meanI) }).squareRoot() / max(1e-6, meanI)
            if cv > 0.35 { return 0 }
        }
        return peaks.count
    }

    static func embedBiomechHybrid79D(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        sampleRateHz: Double = 50.0
    ) -> [Double] {
        let f = extractStationaryHandFeatures(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz
        )
        guard f.hasUsableMotion else { return [] }
        return embedHybrid65D(
            ax: ax, ay: ay, az: az,
            gxDPS: f.hasGyro ? gxDPS : nil, gyDPS: f.hasGyro ? gyDPS : nil, gzDPS: f.hasGyro ? gzDPS : nil,
            sampleRateHz: sampleRateHz
        ) + f.asVector
    }

    static func scoreBiomechHierarchical(
        feats: [Double],
        mu: [Double],
        sd: [Double],
        fw: [Double],
        wg: [Double],
        centroids: [String: [[Double]]],
        familyByLabel: [String: String],
        famMinSim: Double = 0.25,
        exactMinMargin: Double = 0.015
    ) -> (family: String?, label: String?, familySim: Double, exactSim: Double) {
        let d = mu.count
        guard !centroids.isEmpty, d > 0, feats.count >= d,
              [sd, fw, wg].allSatisfy({ $0.count == d }),
              [Array(feats.prefix(d)), mu, sd, fw, wg].allSatisfy({ $0.allSatisfy { $0.isFinite } }),
              sd.allSatisfy({ $0 >= 0.0 }),
              centroids.allSatisfy({ entry in
                  guard let family = familyByLabel[entry.key], !family.isEmpty, !entry.value.isEmpty else { return false }
                  return entry.value.allSatisfy { $0.count == d && $0.allSatisfy { $0.isFinite } }
              }) else { return (nil, nil, 0.0, 0.0) }
        let raw = (0..<d).map { ((feats[$0] - mu[$0]) / max(1e-6, sd[$0])) * fw[$0] - wg[$0] }
        let norm = raw.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        guard norm.isFinite, norm > 1e-12 else { return (nil, nil, 0.0, 0.0) }
        let e = raw.map { $0 / norm }
        let exScores = centroids.map { cls, cts -> (String, Double) in
            let s = cts.map { c in zip(e, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (cls, s)
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        guard exScores.allSatisfy({ $0.1.isFinite }) else { return (nil, nil, 0.0, 0.0) }
        var famScores: [String: Double] = [:]
        for (cls, sc) in exScores {
            guard let fm = familyByLabel[cls] else { return (nil, nil, 0.0, 0.0) }
            if famScores[fm] == nil || sc > famScores[fm]! { famScores[fm] = sc }
        }
        let ranked = famScores.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let topFam = ranked.first else { return (nil, nil, 0.0, 0.0) }
        // A cross-family tie contains no evidence for choosing either family.
        if topFam.key == "unknown" || (ranked.count > 1 && ranked[1].value == topFam.value) {
            return (nil, nil, topFam.value, topFam.value)
        }
        let inFam = exScores.filter { familyByLabel[$0.0] == topFam.key }
        guard let best = inFam.first else { return (nil, nil, 0.0, 0.0) }
        let margin = best.1 - (inFam.count > 1 ? inFam[1].1 : 0.0)
        let famOK = topFam.value >= famMinSim
        let exactOK = famOK && margin >= exactMinMargin
        return (famOK ? topFam.key : nil, exactOK ? best.0 : nil, topFam.value, best.1)
    }
}

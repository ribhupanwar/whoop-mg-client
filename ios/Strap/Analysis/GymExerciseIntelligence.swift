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
        var setID: String? = nil
        var sessionID: String? = nil
        var revision: Int? = nil
        var provenance: String? = nil

        enum CodingKeys: String, CodingKey {
            case startUnix, endUnix, exercise, repCount, confidence, source
            case partialRepsRejected, shadow70DExercise, shadow70DConfidence
            case shadowCanonicalExercise, shadowCanonicalConfidence
            case shadowFamily, shadowHierarchicalExercise, shadowHierarchicalConfidence
            case unilateralAlternating, observedSingleWristReps, inferredAlternatingTotalReps, repEvents
            case titanV2Exercise, titanV2Confidence, titanV2TopCandidates
            case stageERepCount, stageEChannel, stageEPeriodicSet
            case setID, sessionID, revision, provenance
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
            stageEPeriodicSet: Bool? = nil,
            setID: String? = nil,
            sessionID: String? = nil,
            revision: Int? = nil,
            provenance: String? = nil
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
            self.setID = setID
            self.sessionID = sessionID
            self.revision = revision
            self.provenance = provenance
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
            setID = try c.decodeIfPresent(String.self, forKey: .setID)
            sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
            revision = try c.decodeIfPresent(Int.self, forKey: .revision)
            provenance = try c.decodeIfPresent(String.self, forKey: .provenance)
        }

        func withUpdatedOwnership(repCount: Int, repEvents: [RepEvent]) -> ExerciseSetSegment {
            ExerciseSetSegment(
                startUnix: startUnix,
                endUnix: endUnix,
                exercise: exercise,
                repCount: repCount,
                confidence: confidence,
                source: source,
                partialRepsRejected: partialRepsRejected,
                shadow70DExercise: shadow70DExercise,
                shadow70DConfidence: shadow70DConfidence,
                shadowCanonicalExercise: shadowCanonicalExercise,
                shadowCanonicalConfidence: shadowCanonicalConfidence,
                shadowFamily: shadowFamily,
                shadowHierarchicalExercise: shadowHierarchicalExercise,
                shadowHierarchicalConfidence: shadowHierarchicalConfidence,
                unilateralAlternating: unilateralAlternating,
                observedSingleWristReps: repCount,
                inferredAlternatingTotalReps: unilateralAlternating ? (2 * repCount) : nil,
                repEvents: repEvents,
                titanV2Exercise: titanV2Exercise,
                titanV2Confidence: titanV2Confidence,
                titanV2TopCandidates: titanV2TopCandidates,
                stageERepCount: stageERepCount,
                stageEChannel: stageEChannel,
                stageEPeriodicSet: stageEPeriodicSet,
                setID: setID,
                sessionID: sessionID,
                revision: revision,
                provenance: provenance
            )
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

    struct SessionAnalysisHooks {
        var countRepsDetailed: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?, Double) -> (reps: [Double], partialRejected: Int)
        var classifyWindow: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?) -> (ExerciseKind, Double)
        var classifyShadow70D: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?, Double) -> (ExerciseKind, Double)
        var detectRepEventsInternal: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?, Double, ExerciseKind?) -> (reps: [Double], partialRejected: Int, events: [RepEvent])
        var classifyCanonicalShadow56D: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?, Double) -> (ExerciseKind, Double)
        var classifyHierarchicalShadow65D: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?, Double) -> (ExerciseFamily, ExerciseKind, Double)
        var assessWindowQualityV2: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?) -> Bool
        var countRepsPhysicsV2: ([Double], [Double], [Double], [Double]?, [Double]?, [Double]?, Double, String?) -> (count: Int, isPeriodicSet: Bool, acf: Double, ibiCV: Double, dynRMS: Double, angROMDeg: Double, channel: String?)
        var titanBundle: TitanV2Bundle?

        static var live: SessionAnalysisHooks {
            SessionAnalysisHooks(
                countRepsDetailed: { ax, ay, az, gx, gy, gz, hz in
                    let res = GymExerciseIntelligence.countRepsDetailed(
                        ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: hz
                    )
                    return (res.reps, res.partialRejected)
                },
                classifyWindow: { ax, ay, az, gx, gy, gz in
                    GymExerciseIntelligence.classifyWindow(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz)
                },
                classifyShadow70D: { ax, ay, az, gx, gy, gz, hz in
                    GymExerciseIntelligence.classifyShadow70D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: hz)
                },
                detectRepEventsInternal: { ax, ay, az, gx, gy, gz, hz, hint in
                    let res = GymExerciseIntelligence.detectRepEventsInternal(
                        ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: hz, exerciseHint: hint
                    )
                    return (res.reps, res.partialRejected, res.events)
                },
                classifyCanonicalShadow56D: { ax, ay, az, gx, gy, gz, hz in
                    GymExerciseIntelligence.classifyCanonicalShadow56D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: hz)
                },
                classifyHierarchicalShadow65D: { ax, ay, az, gx, gy, gz, hz in
                    GymExerciseIntelligence.classifyHierarchicalShadow65D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: hz)
                },
                assessWindowQualityV2: { ax, ay, az, gx, gy, gz in
                    TitanActivityIntelligence.assessR21WindowQualityV2(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz).ok
                },
                countRepsPhysicsV2: { ax, ay, az, gx, gy, gz, hz, hint in
                    let s = TitanActivityIntelligence.countRepsPhysicsV2(
                        ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, hz: hz, exerciseHint: hint
                    )
                    return (s.count, s.isPeriodicSet, s.acf, s.ibiCV, s.dynRMS, s.angROMDeg, s.channel)
                },
                titanBundle: TitanV2DefaultBundles.decoded
            )
        }
    }

    static func analyzeSession(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS rawGX: [Double]? = nil, gyDPS rawGY: [Double]? = nil, gzDPS rawGZ: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        startUnix: Double = 0.0,
        maxInterRepS: Double = 6.0,
        minRepsPerSet: Int = 3,
        source: String = "r21_primary_100hz",
        strictPeriodicGate: Bool = true,
        sessionID: String? = nil,
        revision: Int = 1,
        provenance: String? = nil
    ) -> Summary {
        analyzeSessionWithHooks(
            ax: ax, ay: ay, az: az,
            gxDPS: rawGX, gyDPS: rawGY, gzDPS: rawGZ,
            sampleRateHz: sampleRateHz,
            startUnix: startUnix,
            maxInterRepS: maxInterRepS,
            minRepsPerSet: minRepsPerSet,
            source: source,
            strictPeriodicGate: strictPeriodicGate,
            sessionID: sessionID,
            revision: revision,
            provenance: provenance,
            hooks: .live
        )
    }

    static func analyzeSessionWithHooks(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS rawGX: [Double]? = nil, gyDPS rawGY: [Double]? = nil, gzDPS rawGZ: [Double]? = nil,
        sampleRateHz: Double = 100.0,
        startUnix: Double = 0.0,
        maxInterRepS: Double = 6.0,
        minRepsPerSet: Int = 3,
        source: String = "r21_primary_100hz",
        strictPeriodicGate: Bool = true,
        sessionID: String? = nil,
        revision: Int = 1,
        provenance: String? = nil,
        hooks: SessionAnalysisHooks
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
        let detailed = hooks.countRepsDetailed(ax, ay, az, gxDPS, gyDPS, gzDPS, sampleRateHz)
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
                let (exI, _) = hooks.classifyWindow(
                    Array(ax[s0..<s1]), Array(ay[s0..<s1]), Array(az[s0..<s1]),
                    gxDPS.map { Array($0[s0..<min($0.count, s1)]) },
                    gyDPS.map { Array($0[s0..<min($0.count, s1)]) },
                    gzDPS.map { Array($0[s0..<min($0.count, s1)]) }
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
        let effectiveSessionID = (sessionID?.isEmpty == false) ? sessionID! : "gym-\(Int64((startUnix * 1000.0).rounded()))"
        let effectiveRevision = max(1, revision)
        let effectiveProvenance = (provenance?.isEmpty == false) ? provenance! : source
        var sets: [ExerciseSetSegment] = []
        var ownedSessTimes: [[Double]] = []
        var acceptedClusters: [[Double]] = []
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
            let qOK = hooks.assessWindowQualityV2(segAx, segAy, segAz, gxS, gyS, gzS)
            let preStageE = hooks.countRepsPhysicsV2(
                Array(ax[w0Pad..<w1Pad]), Array(ay[w0Pad..<w1Pad]), Array(az[w0Pad..<w1Pad]),
                gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                sampleRateHz,
                nil
            )
            if strictPeriodicGate && (qOK || gxS != nil) {
                let preShortOK = cl.count >= minRepsPerSet && preStageE.count >= minRepsPerSet && preStageE.acf >= 0.55 && preStageE.ibiCV <= 0.30 && (preStageE.dynRMS >= 0.12 || preStageE.angROMDeg >= 22.0)
                if !preStageE.isPeriodicSet && !preShortOK {
                    continue
                }
            }

            let (ex, conf) = hooks.classifyWindow(segAx, segAy, segAz, gxS, gyS, gzS)
            let (shEx, shConf) = hooks.classifyShadow70D(segAx, segAy, segAz, gxS, gyS, gzS, sampleRateHz)
            let cc = hooks.detectRepEventsInternal(
                Array(ax[w0Pad..<w1Pad]), Array(ay[w0Pad..<w1Pad]), Array(az[w0Pad..<w1Pad]),
                gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                sampleRateHz, ex
            )
            let (canEx, canConf) = hooks.classifyCanonicalShadow56D(segAx, segAy, segAz, gxS, gyS, gzS, sampleRateHz)
            let (hierFam, hierEx, hierConf) = hooks.classifyHierarchicalShadow65D(segAx, segAy, segAz, gxS, gyS, gzS, sampleRateHz)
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
            var stagedPrevTimes: [Double]? = nil
            var stagedPrevSeg: ExerciseSetSegment? = nil
            if !sets.isEmpty && !ownedSessTimes[ownedSessTimes.count - 1].isEmpty && !currTimes.isEmpty {
                let prevCl = acceptedClusters[acceptedClusters.count - 1]
                var prevTimes = ownedSessTimes[ownedSessTimes.count - 1]
                var prevSeg = sets[sets.count - 1]
                while !prevTimes.isEmpty && !currTimes.isEmpty && (currTimes[0] - prevTimes.last!) < 0.35 {
                    let prevLeaked = prevTimes.last! > prevCl.last! + 0.15 && prevTimes.count > prevCl.count
                    let currLeaked = currTimes[0] < cl[0] - 0.15 && currTimes.count > cl.count
                    let dropPrev = prevLeaked || (!currLeaked && abs(currTimes[0] - cl[0]) < abs(prevTimes.last! - prevCl.last!))
                    if dropPrev && prevTimes.count > 1 {
                        prevTimes.removeLast()
                        let nPrev = prevTimes.count
                        prevSeg = prevSeg.withUpdatedOwnership(
                            repCount: nPrev,
                            repEvents: prevSeg.repEvents.isEmpty ? [] : Array(prevSeg.repEvents.dropLast())
                        )
                        stagedPrevTimes = prevTimes
                        stagedPrevSeg = prevSeg
                    } else if currTimes.count > 1 {
                        currTimes.removeFirst()
                        if useCC && !ccEvsIn.isEmpty {
                            ccEvsIn.removeFirst()
                        }
                    } else {
                        break
                    }
                }
            }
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
            if qOK, let bundle = hooks.titanBundle {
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
            let stageE = hooks.countRepsPhysicsV2(
                Array(ax[w0Pad..<w1Pad]), Array(ay[w0Pad..<w1Pad]), Array(az[w0Pad..<w1Pad]),
                gxDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gyDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                gzDPS.map { Array($0[w0Pad..<min($0.count, w1Pad)]) },
                sampleRateHz,
                tV2Ex ?? ex.rawValue
            )
            if strictPeriodicGate && (qOK || gxS != nil) {
                let shortCoherentOK = repCnt >= minRepsPerSet && stageE.count >= minRepsPerSet && stageE.acf >= 0.55 && stageE.ibiCV <= 0.30 && (stageE.dynRMS >= 0.12 || stageE.angROMDeg >= 22.0)
                if !stageE.isPeriodicSet && !shortCoherentOK {
                    continue
                }
            }

            if let stagedPrevSeg, let stagedPrevTimes {
                sets[sets.count - 1] = stagedPrevSeg
                ownedSessTimes[ownedSessTimes.count - 1] = stagedPrevTimes
            }
            ownedSessTimes.append(currTimes)
            acceptedClusters.append(cl)
            let setStartUnix = startUnix + max(0.0, cl[0] - 1.0)
            let setEndUnix = startUnix + cl.last!
            let setStartMS = Int64((setStartUnix * 100.0).rounded()) * 10
            let setEndMS = Int64((setEndUnix * 100.0).rounded()) * 10
            sets.append(ExerciseSetSegment(
                startUnix: setStartUnix,
                endUnix: setEndUnix,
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
                stageEPeriodicSet: stageE.isPeriodicSet,
                setID: "set-\(setStartMS)-\(setEndMS)",
                sessionID: effectiveSessionID,
                revision: effectiveRevision,
                provenance: effectiveProvenance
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
        var exScores: [(String, Double)] = []
        for (cls, cts) in centroids {
            let scores: [Double] = cts.map { centroid in
                zip(e, centroid).reduce(0.0) { (sum: Double, pair: (Double, Double)) -> Double in
                    sum + pair.0 * pair.1
                }
            }
            exScores.append((cls, scores.max() ?? 0.0))
        }
        exScores.sort { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0 < rhs.0 }
            return lhs.1 > rhs.1
        }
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
    // MARK: - Lab V9 PCA-Subspace + Diagonal-Mahalanobis OOD Rejection (Shadow Mode)

    struct SubspaceOODClassStats: Codable, Equatable {
        let mu: [Double]
        let sd: [Double]
    }

    struct SubspaceOODModel: Codable, Equatable {
        let fisherMu: [Double]
        let fisherSd: [Double]
        let fisherFw: [Double]
        let fisherWg: [Double]
        let fisherCentroids: [String: [[Double]]]
        let diagGMu: [Double]
        let diagGSd: [Double]
        let diagClsStats: [String: SubspaceOODClassStats]
        let pcaMu: [Double]
        let pcaSd: [Double]
        let pcaProj: [[Double]]
        let pcaEvals: [Double]
        let pcaTailVar: Double
        let gateWeights: [Double]
        let gateBias: Double
        let gateThreshold: Double
        let familyByLabel: [String: String]

        enum CodingKeys: String, CodingKey {
            case fisherMu = "fisher_mu"
            case fisherSd = "fisher_sd"
            case fisherFw = "fisher_fw"
            case fisherWg = "fisher_wg"
            case fisherCentroids = "fisher_centroids"
            case diagGMu = "diag_g_mu"
            case diagGSd = "diag_g_sd"
            case diagClsStats = "diag_cls_stats"
            case pcaMu = "pca_mu"
            case pcaSd = "pca_sd"
            case pcaProj = "pca_proj"
            case pcaEvals = "pca_evals"
            case pcaTailVar = "pca_tail_var"
            case gateWeights = "gate_weights"
            case gateBias = "gate_bias"
            case gateThreshold = "gate_threshold"
            case familyByLabel = "family_by_label"
        }
    }

    struct SubspaceOODDecision: Codable, Equatable {
        let accepted: Bool
        let oodProb: Double
        let topExercise: String?
        let topFamily: String?
        let hierarchicalExercise: String?
        let cosSim: Double
        let margin: Double
        let diagMahal: Double
        let difs: Double
        let dffs: Double
        let rejectedReason: String?
    }

    private static let defaultV9BundlePart0: String = #"{"fisher_mu":[1.018441,0.701655,0.392386,0.34275,0.354576,0.370462,0.994569,0.18478,-0.315311,-0.068057,-0.025448,0.569442,0.491184,1.302176,0.358212,-0.275352,-0.260473,-0.053599,0.075982,0.161048,0.403766,0.140456,-0.142194,-0.094441,-0.066653,0.124926,32.376011,82.754821,0.119991,-0.216945,-0.060835,0.063095,0.133417,32.920319,85.283536,0.01562,-0.124989,-0.093007,0.039599,0.741657,90.743184,240.471498,0.225326,-0.24653,-0.243686,0.024966,0.294771,0.440632,0.264597,0.398594,0.437491,0.163916,0.287604,0.460898,0.251498,0.503161,-0.480894,0.119066,0.632202,1.196471,0.875074,0.124926,0.933696,-0.093276,0.797751,0.661133,1.226816,9.94887,0.290345,0.836234,0.745361,1.81625,0.209449,0.321245,0.280774,3.819246,-0.290849,0.53405,1.16988],"fisher_sd":[0.409756,0.288259,0.237448,0.311064,0.23975,0.424848,1.169134,0.228894,0.213144,0.316333,0.437311,0.26104,0.504223,1.424925,0.32268,0.337708,0.487427,0.528409,0.06428,0.214213,0.538837,0.24725,0.212192,0.288022,0.307731,0.114507,36.014414,90.879425,0.227616,0.224501,0.313573,0.374451,0.137291,42.490024,113.632688,0.279291,0.258637,0.328647,0.382417,0.195274,91.230113,227.026498,0.393894,0.35302,0.497537,0.550698,0.232343,0.197457,0.257054,0.200533,0.132876,0.219594,0.219355,0.21698,0.239344,0.141411,0.888987,0.227171,0.153508,0.57545,0.114507,0.114507,0.301012,0.206241,0.090524,0.669304,1.464923,10.762807,0.219513,0.097796,0.745826,1.213149,0.452452,0.237407,0.159033,2.09244,0.4795,0.298951,0.349974],"fisher_fw":[1.62124,1.557381,1.461303,1.561025,1.079788,2.042999,1.992198,1.103905,0.75746,0.551704,0.486557,1.158837,1.583619,1.498615,1.326886,0.932813,0.8041,0.719084,0.666504,1.41232,1.279804,0.635417,0.45,0.499595,0.45,0.717287,1.529997,1.465531,0.690812,0.497702,0.517198,0.45,0.657888,1.427807,1.398816,0.702516,0.45,0.45918,0.45,0.944455,1.768904,1.694078,1.453863,0.859682,0.796084,0.675816,1.054862,1.19456,1.302576,1.234595,0.511661,1.461038,1.007751,0.928101,1.054541,1.281916,1.356138,0.479075,1.013296,0.97482,0.717287,0.717287,0.667699,1.135325,0.637901,1.917413,2.008306,1.951597,1.494514,1.167846,1.902239,1.407559,0.563572,1.096379,0.713668,1.768284,1.079788,1.236225,0.815665],"fisher_wg":[0.0,-0.0,0.0,0.0,-0.0,0.0,0.0,-0.0,-0.0,-0.0,-0.0,-0.0,-0.0,0.0,0.0,-0.0,0.0,-0.0,-0.0,-0.0,-0.0,0.0,-0.0,0.0,-0.0,-0.0,0.0,-0.0,-0.0,0.0,-0.0,-0.0,0.0,0.0,-0.0,0.0,0.0,-0.0,-0.0,-0.0,0.0,-0.0,-0.0,-0.0,-0.0,0.0,0.0,-0.0,-0.0,0.0,0.0,0.0,0.0,0.0,-0.0,0.0,-0.0,0.0,0.0,-0.0,-0.0,-0.0,-0.0,-0.0,0.0,0.0,0.0,0.0,0.0,0.0,-0.0,0.0,-0.0,0.0,-0.0,0.0,0.0,-0.0,0.0],"fisher_centroids":{"bicep_curls":[[-0.108252,0.104669,0.080181,-0.126176,0.057454,0.031057,0.02912,0.119666,0.00275,-0.001067,-0.009682,-0.042638,-0.018254,-0.027131,0.160817,0.086066,-0.053121,-0.068404,-0.032684,-0.01848,-0.023092,-0.040861,0.07276,-0.001951,-0.011194,-0.044366,-0.00562,0.000358,0.012414,0.008149,0.016496,-0.044661,-0.052651,-0.028307,-0.031873,0.014921,0.025663,0.01311,-0.006234,0.087397,0.061034,0.114073,0.130521,-0.079663,0.078636,-0.067235,0.278334,-0.172004,-0.166584,0.08689,0.00362,-0.100156,0.253737,-0.133417,-0.105914,0.074386,-0.209528,0.055279,0.049866,0.312168,0.044366,-0.044366,-0.062663,-0.21513,0.038047,-0.010764,0.003106,-0.052904,0.226951,-0.107896,0.044029,0.285748,-0.031332,-0.14712,-0.125483,0.399232,0.057454,0.066703,0.071603],[-0.113847,0.087878,0.094652,-0.135835,0.049899,0.050322,0.062359,0.16748,-0.035297,0.006155,-0.024469,-0.050275,-0.007207,-0.017822,0.17742,0.117965,-0.033027,-0.094799,0.002547,0.016183,0.015323,0.103896,0.08135,-0.056046,-0.076103,-0.044075,-0.016748,-0.018338,-0.037636,0.036847,0.008982,-0.025424,-0.005642,0.020265,0.014709,0.113523,-0.054266,0.023978,-0.026367,0.039725,0.039741,0.078183,0.152146,-0.038553,0.023238,-0.025999,0.261594,-0.171163,-0.148603,0.136231,-0.017585,-0.11684,0.219634,-0.10496,-0.102521,-0.002932,-0.144452,0.05573,0.037446,0.298637,0.044075,-0.044075,-0.034606,-0.151172,0.068104,0.008811,0.011258,-0.03455,0.25497,-0.043163,0.034654,0.452435,-0.028456,-0.129175,-0.11427,0.296655,0.049899,0.06228,0.023884],[-0.118395,0.073688,0.113696,-0.125551,0.041087,0.050557,0.056115,0.211183,-0.027362,-0.000153,-0.020822,-0.054045,-0.005664,-0.0176,0.182954,0.187167,-0.035185,-0.100781,0.03164,0.034333,0.033767,0.1473,0.073069,-0.060997,-0.078672,-0.028956,0.004416,0.015413,-0.005146,0.002465,-0.008876,-0.004833,-0.017787,0.003686,0.012693,0.055196,-0.020647,-0.008698,-0.018736,0.040309,0.033706,0.06819,0.146957,-0.054476,0.008415,-0.013576,0.244051,-0.148764,-0.147785,0.163656,-0.032861,-0.120083,0.264337,-0.138198,-0.111155,-0.023641,-0.164437,0.004386,0.017797,0.341876,0.028956,-0.028956,-0.024776,-0.188906,0.090434,0.013855,0.012488,-0.026389,0.26236,-0.061084,0.029117,0.338343,-0.027897,-0.065809,-0.064097,0.311191,0.041087,0.050602,0.007869],[-0.113454,0.083514,0.109222,-0.151605,0.036468,0.036274,0.044292,0.125995,0.022932,-0.001699,-0.00991,-0.019256,-0.001358,-0.016165,0.176911,0.130669,-0.038335,-0.111625,-0.038981,-0.021638,-0.016472,0.048603,0.033756,-0.032167,-0.034016,-0.043767,-0.019833,-0.015383,0.008105,0.02607,-0.022625,0.013546,-0.036941,-0.011432,-0.009683,0.070008,-0.018101,0.002226,-0.047456,0.071078,0.04028,0.089966,0.165951,-0.012059,0.02484,-0.029934,0.240615,-0.145434,-0.146739,0.125453,-0.011229,-0.116173,0.283981,-0.148697,-0.11918,-0.005065,-0.179519,0.118092,0.049162,0.229563,0.043767,-0.043767,-0.034427,-0.186136,-0.004381,0.002455,0.008924,-0.06554,0.291427,-0.041959,0.026355,0.36356,-0.029708,-0.108948,-0.083285,0.400923,0.036468,0.046197,0.022007],[-0.117132,0.070584,0.116268,-0.138984,0.052307,0.05332,0.060565,0.203499,-0.005532,0.000708,-0.02559,-0.058847,-0.009105,-0.018887,0.179022,0.147505,-0.04067,-0.077053,0.017025,0.013482,0.011561,0.105965,0.059223,-0.055189,-0.031484,-0.032788,-0.008782,-0.003276,-0.024445,0.011598,-0.002911,-0.021441,-0.016731,-0.002021,-0.011158,0.048439,-0.034948,0.010242,0.004202,0.042203,0.018821,0.034113,0.154372,-0.017764,0.012648,0.004265,0.245178,-0.155411,-0.143476,0.174786,-0.043615,-0.11353,0.223979,-0.102631,-0.109087,0.01889,-0.154937,0.086522,0.031622,0.341135,0.032788,-0.032788,-0.006617,-0.164939,0.057392,0.010809,0.018131,-0.055219,0.28423,-0.007636,0.012428,0.377589,-0.025229,-0.095623,-0.062743,0.355651,0.052307,0.059698,-0.008752],[-0.1104,0.059833,0.131683,-0.151811,0.050456,0.056434,0.072417,0.173275,-0.045419,0.009695,-0.015445,-0.035357,0.002297,-0.011052,0.192519,0.159269,-0.034532,-0.10139,-0.033578,-0.009657,-0.012506,0.019485,0.045382,-0.018862,-0.046523,-0.045931,-0.015137,-0.009112,-0.050321,-0.00451,0.00584,-0.007618,-0.023224,0.013993,0.004533,0.076183,-0.05088,-0.003371,-0.020084,0.058903,0.055294,0.102007,0.139753,-0.035261,-0.005081,-0.025982,0.250298,-0.166813,-0.139639,0.140439,-0.021172,-0.115189,0.194879,-0.078523,-0.106012,-0.030984,-0.116422,-0.016671,0.042142,0.332599,0.045931,-0.045931,-0.036518,-0.121018,0.104146,0.014495,0.014258,-0.049653,0.227365,-0.028901,0.044274,0.451915,-0.026612,-0.112197,-0.061173,0.350307,0.050456,0.064036,0.027736],[-0.124818,0.027656,0.109281,-0.023759,0.048068,0.050106,0.053416,0.179881,-0.026985,-0.008138,-0.014499,-0.041285,-0.004683,-0.015712,0.16701,0.145705,-0.065481,-0.073508,-0.014234,0.008049,0.007699,0.142491,0.053395,-0.061747,-0.049768,-0.021215,0.02252,0.045188,0.005494,-0.007649,-0.008779,0.002964,-0.060992,-0.068553,-0.062849,-0.010984,0.01288,0.022927,-0.022042,0.077941,0.037954,0.080016,0.213049,-0.010781,0.012336,-0.014852,0.262467,-0.156997,-0.161444,0.162122,-0.027122,-0.128341,0.305673,-0.155165,-0.13332,0.001772,-0.205989,0.055876,0.025959,0.205122,0.021215,-0.021215,-0.013913,-0.222799,0.054401,0.007695,0.009582,-0.041678,0.244817,-0.105368,0.023293,0.361252,-0.031642,-0.128303,-0.088341,0.295123,0.048068,0.062201,0.005092],[-0.123839,0.080449,0.097909,-0.086506,0.03272,0.031178,0.024335,0.063903,0.021006,0.004706,-0.045862,-0.011775,-0.018485,-0.025519,0.117042,0.153762,-0.032376,-0.092972,-0.047826,-0.034113,-0.046025,-0.094166,0.043379,-0.013866,-0.029984,-0.069981,-0.037831,-0.038271,-0.10066,0.096842,0.011987,-0.015894,-0.052782,-0.012372,-0.010864,-0.014401,0.037398,0.027519,0.034898,0.107306,0.091603,0.154371,0.127324,-0.039666,0.04766,-0.044073,0.286949,-0.191418,-0.159936,0.076818,-0.019086,-0.050039,0.278736,-0.151938,-0.110811,0.038073,-0.177257,0.028345,0.020951,0.017834,0.069981,-0.069981,-0.076257,-0.135204,-0.024159,-0.010094,-0.00611,-0.085058,0.225353,-0.090457,0.06826,0.43565,-0.033699,-0.187095,-0.148392,0.347921,0.03272,0.025353,0.095836]],"dumbbell_rows":[[-0.049568,0.186583,0.114422,-0.312644,0.028733,-0.133791,-0.137176,-0.36388,0.097053,0.037723,-0.0498,-0.018773,-0.135873,-0.123083,0.056832,-0.173463,0.060036,0.000693,-0.022303,-0.096773,-0.083188,-0.011923,0.015732,0.020737,-0.06953,0.138731,-0.036019,-0.020483,0.095026,-0.101539,0.013658,-0.051469,-0.009841,-0.106811,-0.103374,-0.076047,0.067124,-0.011091,-0.070814,-0.097182,-0.174108,-0.165139,0.030639,-0.10163,0.014336,-0.052574,0.086512,-0.008491,-0.089446,0.037374,0.03397,-0.099084,-0.00114,0.040418,-0.04054,-0.181681,-0.044476,-0.037323,0.132736,-0.093872,-0.138731,0.138731,-0.003028,-0.067913,0.083134,-0.163951,-0.170037,-0.079382,-0.14247,-0.227191,-0.170646,-0.077775,-0.051088,0.146572,0.139936,-0.227597,0.028733,0.049176,-0.036555],[-0.019789,0.201522,0.030559,-0.256469,0.08506,-0.102498,-0.11111,-0.143536,-0.141675,0.08865,-0.077907,-0.119799,-0.144675,-0.132694,-0.059013,-0.149892,0.162008,-0.101344,0.083984,-0.049965,-0.042289,-0.057979,0.010904,0.079555,-0.030734,0.107037,-0.042507,-0.037765,0.049311,-0.111849,0.101581,-0.089259,0.10945,-0.055747,-0.051676,-0.106789,0.079304,0.017752,-0.009989,-0.193114,-0.177086,-0.17467,-0.018663,-0.103969,0.155719,-0.072652,-0.103973,-0.009047,0.123625,-0.040429,0.024783,0.00087,-0.112486,-0.029169,0.137924,-0.160136,-0.064521,-0.030945,0.084349,-0.081263,-0.107037,0.107037,0.010329,-0.084253,0.023852,-0.149302,-0.152276,-0.029402,-0.168014,-0.223073,-0.158589,-0.106688,-0.046629,0.164528,0.094791,-0.291666,0.08506,0.130462,-0.044438],[-0.009733,0.202667,0.037785,-0.244336,0.10634,-0.117379,-0.118424,-0.135258,-0.147684,0.067588,-0.075648,-0.108631,-0.155411,-0.139734,-0.068464,-0.12267,0.160659,-0.085978,0.008908,-0.087658,-0.080387,-0.076259,0.033136,0.032817,0.003242,0.128721,-0.046451,-0.036636,0.082672,-0.125388,0.087745,-0.075668,0.018429,-0.10057,-0.096385,-0.086722,0.061788,0.031627,0.007794,-0.117987,-0.178291,-0.166887,-0.049203,-0.057658,0.127991,-0.064294,-0.053743,-0.001406,0.061162,-0.003514,0.038711,-0.06309,-0.074951,0.018231,0.053101,-0.169141,-0.113804,-0.038348,0.080918,-0.067144,-0.128721,0.128721,0.002702,-0.139418,0.0147,-0.169957,-0.168959,-0.070554,-0.199552,-0.24654,-0.175237,-0.079523,-0.048624,0.171732,0.101568,-0.292098,0.10634,0.146251,-0.039044],[-0.029107,0.222566,0.016258,-0.251373,0.109881,-0.118221,-0.123565,-0.161057,-0.011078,0.031865,0.001129,-0.090721,-0.155529,-0.144267,-0.017277,-0.128899,0.095428,0.010945,-0.041077,-0.101046,-0.093367,-0.078621,0.045699,-0.030209,-0.041827,0.100953,-0.073627,-0.069896,0.12372,-0.128862,0.055189,-0.088304,-0.021589,-0.105151,-0.104759,-0.134443,0.060573,-0.014038,-0.075753,-0.056156,-0.185909,-0.178103,-0.050974,-0.052822,0.078223,-0.055392,0.029241,0.049916,-0.074446,0.039553,0.007124,-0.055054,-0.006212,0.059361,-0.055188,-0.221221,-0.101024,-0.033992,0.158423,-0.072933,-0.100953,0.100953,0.015982,-0.121385,0.042496,-0.17329,-0.173427,-0.09593,-0.178534,-0.292226,-0.190804,-0.071265,-0.048133,0.1461,0.121133,-0.237714,0.109881,0.149911,-0.062557],[-0.045333,0.20706,0.088545,-0.257717,0.010626,-0.1664,-0.163953,-0.211449,0.019643,0.094715,-0.04908,-0.013934,-0.156835,-0.141159,0.028531,-0.141083,0.062729,0.006582,0.008082,-0.094274,-0.082469,-0.080102,0.022676,0.050881,-0.04019,0.093439,-0.069487,-0.054595,0.136573,-0.123379,0.027531,-0.036527,-0.006303,-0.098079,-0.097372,-0.07736,0.010601,0.03118,0.012278,-0.065783,-0.187514,-0.178127,0.039932,-0.063352,0.016605,-0.016773,0.046426,0.009674,-0.05992,0.058354,0.031123,-0.116839,-0.038081,0.084784,-0.050812,-0.271576,-0.000982,-0.046521,0.075264,-0.088518,-0.093439,0.093439,-0.023399,-0.052195,0.066336,-0.192505,-0.197722,-0.098533,-0.17882,-0.237731,-0.191035,-0.075366,-0.055896,0.161019,0.14077,-0.31838,0.010626,0.015916,-0.018323],[-0.0313,0.219519,0.010134,-0.273569,0.122021,-0.096028,-0.09744,-0.211069,-0.044661,-0.015889,-0.042324,-0.131198,-0.149524,-0.136046,-0.054542,-0.094458,0.100481,-0.078167,0.025517,-0.075559,-0.070767,-0.026652,0.022865,0.020549,-0.015058,0.099309,-0.058806,-0.064399,0.001441,-0.050561,0.013104,-0.0792,0.001185,-0.099774,-0.0975,-0.055723,0.035674,-0.042949,-0.017303,-0.077873,-0.173816,-0.165103,-0.006689,-0.075042,0.087468,-0.101037,0.053795,-0.023409,-0.040435,0.032663,0.014568,-0.06047,-0.022718,-0.030057,0.052748,-0.17029,-0.078425,-0.032219,0.143239,-0.029729,-0.099309,0.099309,0.030016,-0.105621,0.033259,-0.156544,-0.158221,-0.010192,-0.176519,-0.394066,-0.175504,-0.034762,-0.048688,0.108572,0.119479,-0.313841,0.122021,0.187607,-0.070226],[-0.021191,0.18857,-0.013932,-0.178348,0.102741,-0.08271,-0.083806,-0.129485,-0.10976,0.107182,-0.070757,-0.129178,-0.137703,-0.124577,-0.130025,-0.085861,0.169867,-0.0796,0.065185,-0.041674,-0.034006,-0.091657,0.05552,0.074279,0.011025,0.090185,-0.040466,-0.034716,-0.05503,0.025183,0.105286,-0.061105,0.021326,-0.068981,-0.065493,-0.161645,0.116247,0.022163,0.034677,-0.091158,-0.156475,-0.149877,-0.107604,-0.03761,0.187862,-0.085742,-0.085317,0.013487,0.083928,-0.047946,0.023703,0.010859,-0.083449,-0.03429,0.115352,-0.173788,-0.087979,-0.034505,0.060651,-0.023864,-0.090185,0.090185,0.005415,-0.137204,0.0358,-0.139309,-0.148824,0.0194,-0.185549,-0.348342,-0.15129,-0.099282,-0.049246,0.170455,0.086989,-0.333112,0.102741,0.155589,-0.047267],[-0.031817,0.161508,-0.175359,-0.023317,0.124841,-0.082506,-0.077812,-0.145981,-0.055018,0.017698,0.038255,-0.166292,-0.147834,-0.133976,-0.193875,-0.063199,0.051512,0.048716,0.100993,-0.034475,-0.023991,-0.091048,0.019526,0.002713,-0.040967,0.041796,-0.089411,-0.092859,-0.14764,0.123071,-0.051803,-0.079905,0.097815,-0.048454,-0.043016,-0.183337,0.001347,-0.069057,-0.059665,-0.130998,-0.173587,-0.168647,-0.331639,0.051052,-0.002124,-0.038925,-0.033707,0.009033,0.030055,-0.153904,0.162799,-0.114971,-0.073794,0.010802,0.059645,-0.147138,-0.072593,-0.027105,0.067444,0.00591,-0.041796,0.041796,0.044167,-0.132324,0.040346,-0.139065,-0.143544,-0.02413,-0.159566,-0.202753,-0.168385,-0.085677,-0.032446,0.177271,0.056571,-0.288571,0.124841,0.15826,-0.082992]],"dumbbell_shoulder_press":[[-0.011226,0.182177,-0.089124,-0.169831,0.190305,-0.127282,-0.120173,0.018073,-0.008707,-0.047595,0.067061,-0.220315,-0.167763,-0.150817,-0.098037,0.055066,0.003381,0.036986,0.076459,-0.076233,-0.066309,-0.008947,0.000928,8.2e-05,0.042989,0.086263,-0.107441,-0.10302,0.007956,0.026629,-0.046671,0.046053,0.141763,-0.060632,-0.053424,0.033187,0.011981,-0.0516,0.04972,-0.209688,-0.182007,-0.185001,-0.183318,0.056693,0.022198,0.033929,0.062763,0.022734,-0.089094,0.024671,0.039255,-0.094489,0.094179,-0.033075,-0.056252,0.05915,0.250091,-0.032138,0.054439,0.016906,-0.086263,0.086263,0.010241,0.236644,-0.053226,-0.17297,-0.151406,-0.104642,-0.213071,-0.128711,-0.17625,-0.081451,-0.031002,-0.115187,-0.074897,-0.238954,0.190305,0.220634,-0.030733],[-0.014704,0.190179,-0.10202,-0.165094,0.200875,-0.113306,-0.110709,0.006127,0.008407,-0.03334,-0.025182,-0.249202,-0.17392,-0.156583,-0.158726,0.07751,0.026312,-0.002549,0.119595,-0.071011,-0.060422,0.017047,0.005135,-0.015389,-0.0275,0.059187,-0.098924,-0.096954,-0.018719,0.002166,-0.026492,-0.043519,0.114822,-0.062561,-0.05884,0.035775,-0.018141,-0.020165,-0.055145,-0.16159,-0.173637,-0.177619,-0.248492,0.137955,-0.059501,-0.08043,0.125108,-0.05646,-0.092345,0.090101,-0.00737,-0.084637,0.059262,-0.115743,0.062389,-0.006668,0.198544,-0.033314,0.066803,-0.009872,-0.059187,0.059187,0.006361,0.191354,0.00715,-0.167883,-0.153358,-0.095243,-0.215207,-0.101901,-0.17058,-0.09128,-0.034652,-0.042626,-0.031136,-0.235059,0.200875,0.21878,-0.031809],[-0.014383,0.194639,-0.108673,-0.181561,0.111953,-0.158518,-0.147033,0.065176,-0.007244,0.000156,0.031024,-0.160999,-0.170796,-0.152638,0.037306,0.006566,-0.02065,0.045877,0.118299,-0.082141,-0.070383,0.030629,0.00391,-0.015291,0.004836,0.065967,-0.127052,-0.124549,-0.070231,0.020427,0.021798,0.009957,0.173514,-0.078816,-0.080711,0.012918,0.019602,-0.040159,0.012411,-0.226065,-0.200716,-0.207078,-0.004755,-0.052674,0.060785,0.019019,0.143475,-0.076678,-0.095909,0.131775,-0.015882,-0.114966,0.033027,-0.029449,-0.001339,-0.031231,0.208771,-0.033938,0.050353,-0.013921,-0.065967,0.065967,0.022433,0.185673,0.016744,-0.190696,-0.173034,-0.133033,-0.204902,-0.185944,-0.199562,-0.066031,-0.031577,-0.19522,-0.13346,-0.226593,0.111953,0.160511,-0.054322],[-0.012681,0.177295,-0.064882,-0.179858,0.157695,-0.140616,-0.132821,0.001705,0.026776,-0.018005,0.073732,-0.227135,-0.171929,-0.155856,-0.137564,0.036969,0.038204,0.056752,0.167465,-0.067197,-0.059231,0.054041,-0.019268,-0.062227,0.066545,0.048191,-0.123046,-0.117972,-0.042595,0.041295,0.006939,0.041165,0.169874,-0.073557,-0.06735,0.005061,0.026584,-0.049679,0.042218,-0.208666,-0.191538,-0.195451,-0.145596,0.045993,0.050435,0.063589,0.080811,-0.029443,-0.065534,0.034987,0.013605,-0.061318,-0.00818,0.046187,-0.039732,0.03612,0.194408,-0.031405,0.056126,-0.046976,-0.048191,0.048191,0.03405,0.176313,0.008053,-0.179438,-0.157688,-0.104172,-0.206369,-0.198294,-0.190735,-0.054536,-0.030253,-0.186264,-0.065592,-0.228371,0.157695,0.207535,-0.063511],[-0.013554,0.190052,-0.080351,-0.196928,0.155862,-0.145707,-0.144114,0.003562,0.042669,-0.005926,0.027115,-0.189865,-0.172515,-0.154387,-0.015879,0.083348,-0.021919,0.038766,0.084634,-0.08169,-0.072844,0.044034,0.017284,-0.040966,0.036223,0.072629,-0.118308,-0.116542,-0.044904,0.003778,-0.0039,0.05629,0.114961,-0.084912,-0.078177,-0.010779,0.015321,-0.000955,0.042968,-0.172109,-0.194999,-0.20052,-0.100261,0.044966,0.022454,0.06138,0.048283,-0.036877,-0.023001,0.100883,-0.009334,-0.092896,0.087613,-0.037285,-0.045618,0.064288,0.220583,-0.033304,0.051519,-0.011372,-0.072629,0.072629,0.028651,0.166081,-0.010204,-0.186095,-0.165275,-0.10011,-0.207697,-0.222041,-0.196617,-0.051935,-0.034399,-0.207985,-0.134168,-0.253244,0.155862,0.212906,-0.058299],[-0.012656,0.16576,-0.060352,-0.164111,0.171936,-0.113597,-0.103517,-0.031136,0.013582,-0.005548,0.106082,-0.205546,-0.155087,-0.140697,-0.137023,0.049103,0.019947,0.037231,0.084253,-0.064368,-0.057647,0.00883,-0.01592,-0.02201,0.080492,0.069857,-0.109791,-0.107141,-0.053311,0.058088,0.002429,0.046679,0.14841,-0.071979,-0.065973,0.021472,0.012176,-0.009702,0.116909,-0.20373,-0.181979,-0.185166,-0.211398,0.097266,0.041766,0.065607,0.089687,-0.025456,-0.07878,-0.023406,0.043837,-0.050449,0.091173,-0.012004,-0.075073,0.08845,0.244601,-0.029364,0.068329,-0.071138,-0.069857,0.069857,0.080872,0.212187,-0.078594,-0.157319,-0.13638,-0.089561,-0.19026,-0.130561,-0.180419,-0.058938,-0.024653,-0.174673,-0.125525,-0.212712,0.171936,0.202098,-0.102339],[-0.020142,0.159581,-0.053107,-0.165695,0.110081,-0.132059,-0.123361,0.046407,0.027284,-0.023818,0.047098,-0.18236,-0.15485,-0.141356,-0.062514,0.026787,-0.000623,0.053452,0.172502,-0.061492,-0.052881,0.05087,0.000186,-0.031312,0.032042,0.170233,-0.067819,-0.065898,-0.015145,0.021523,0.009181,0.028068,0.113454,-0.070571,-0.066182,0.028626,-0.009267,-0.008089,0.075278,-0.245949,-0.181602,-0.187236,-0.16408,0.031331,0.034037,0.023077,0.130612,-0.047187,-0.106255,0.084598,-0.012213,-0.070322,0.072568,0.004656,-0.074391,0.056562,0.245211,-0.029266,0.000269,-0.093789,-0.170233,0.170233,0.016371,0.221655,0.001952,-0.164068,-0.143385,-0.077226,-0.184573,-0.246236,-0.164718,-0.056216,-0.03064,-0.16727,-0.089237,-0.232648,0.110081,0.160431,0.001322],[-0.017265,0.196085,-0.14259,-0.129815,0.176789,-0.095883,-0.093429,0.090053,-0.169733,0.099514,-0.063425,-0.187104,-0.151873,-0.134628,-0.023319,-0.143632,0.126747,-0.041891,0.030006,-0.074557,-0.061953,0.047528,-0.020262,0.016621,0.01296,0.199566,0.003524,0.008149,0.014556,0.016876,0.019113,0.043683,-0.035117,-0.077989,-0.073508,-0.031562,0.012938,0.024774,0.033096,-0.118642,-0.148564,-0.152577,-0.321645,0.201387,0.061822,0.056294,-0.105871,0.05009,0.07621,0.048285,0.021438,-0.089223,-0.006789,-0.045406,0.053282,-0.011904,0.173304,-0.027626,0.117351,-0.013555,-0.199566,0.199566,-0.065435,0.142625,-0.06218,-0.151429,-0.144211,-0.122194,-0.174839,-0.03749,-0.120242,-0.094586,-0.035318,0.066286,0.073717,-0.174854,0.176789,0.195996,0.114582]],"jumping_jacks":[[0.192172,0.040944,-0.029729,-0.01804,0.022271,0.280651,0.258367,-0.076198,0.054126,-0.017693,-0.020969,-0.035703,0.166407,0.152124,-0.08698,0.03012,-0.007579,-0.028515,0.032118,0.235999,0.208146,-0.052735,0.010666,0.009506,-0.018173,0.009669,0.218372,0.207771,-0.010229,0.014552,0.001014,-0.009173,0.026134,0.231355,0.224342,-0.029492,-0.004099,0.009751,-0.008953,-0.033843,0.185128,0.179969,-0.067189,0.017155,-0.006453,-0.025291,-0.056177,-0.085165,0.134035,-0.105797,-0.026085,0.159405,-0.040993,-0.033313,0.073629,0.111762,-0.039858,0.042431,0.028267,-0.009901,-0.009669,0.009669,-0.003013,-0.044011,0.016104,0.249984,0.276275,0.263792,0.00283,0.007406,0.240199,-0.048569,0.018434,0.075728,-0.005367,-0.020084,0.022271,0.031733,-0.006708],[0.18248,0.069637,-0.022442,-0.079161,0.034896,0.286069,0.255049,-0.025796,0.037318,-0.050967,-0.03135,-0.030748,0.151288,0.147339,-0.118569,0.054237,-0.047357,-0.051613,-0.008522,0.124096,0.10739,-0.057387,-0.003579,0.025843,0.017563,0.01401,0.253598,0.254162,-0.044511,0.018105,-0.030027,-0.024299,-0.016977,0.102167,0.093484,-0.01436,0.014299,-0.001909,-0.01525,0.006318,0.226715,0.196359,-0.098396,0.060638,-0.057625,-0.059861,-0.064377,-0.110482,0.164394,-0.122694,-0.053129,0.224395,-0.038418,-0.057979,0.096566,0.162779,-0.069379,-0.009922,0.059809,-0.016594,-0.01401,0.01401,-0.012079,-0.060754,0.025417,0.220319,0.260766,0.274717,-0.039214,0.012098,0.242688,-0.07251,0.056258,0.09276,-0.013964,-0.021695,0.034896,0.043572,0.004416],[0.216562,0.034295,-0.017841,-0.006348,0.002241,0.256359,0.260029,-0.050844,0.030972,-0.041854,-0.023057,-0.01009,0.204462,0.202911,-0.082662,0.044098,-0.042963,-0.040914,0.018406,0.21978,0.208513,-0.042469,0.002757,-0.009424,-0.010711,-0.002464,0.192523,0.177368,-0.026939,0.030351,-0.014349,-0.010837,0.007669,0.19549,0.190833,-0.04444,-0.004195,-0.001559,-0.011714,-0.005838,0.219953,0.208544,-0.082368,0.050445,-0.046679,-0.047878,-0.052027,-0.099772,0.141639,-0.092679,-0.009752,0.117008,-0.038815,-0.069882,0.109209,0.12707,-0.047294,-0.007196,-0.001151,-0.01187,0.002464,-0.002464,-0.001789,-0.045168,0.04613,0.258526,0.265312,0.253834,-0.019389,0.020904,0.246636,-0.058981,0.01614,0.078127,-0.011569,-0.01298,0.002241,0.013295,-0.007335],[0.213048,0.052173,-0.023623,-0.041621,0.005281,0.274501,0.257927,-0.046321,0.023183,-0.032024,-0.016625,-0.003873,0.213265,0.203771,-0.098378,0.060991,-0.040707,-0.038387,-0.003113,0.156595,0.134705,-0.02994,0.008281,-0.01785,-0.017174,-0.002223,0.192404,0.187395,-0.042952,0.027278,-0.010785,-0.010498,-0.004662,0.148865,0.148077,-0.045017,0.012945,-0.016126,-0.021673,0.006422,0.229733,0.207788,-0.084985,0.062272,-0.046221,-0.044968,-0.055243,-0.111438,0.155,-0.095497,-0.035462,0.164476,-0.05108,-0.077672,0.128994,0.136036,-0.060043,0.023168,0.011653,-0.015101,0.002223,-0.002223,-0.00014,-0.061459,0.039813,0.261019,0.27858,0.276501,-0.001362,0.022663,0.244421,-0.06324,0.009202,0.070972,-0.012728,0.000892,0.005281,0.014564,-0.009988],[0.211678,0.057163,-0.032347,-0.052065,0.014485,0.279182,0.265246,-0.047934,0.03043,-0.048429,-0.029985,-0.010975,0.195802,0.17961,-0.092468,0.049784,-0.050582,-0.052256,-0.007714,0.139478,0.110304,-0.029657,0.014152,-0.013633,-0.010241,0.000518,0.201147,0.180249,-0.03579,0.035678,-0.018094,-0.017527,-0.009028,0.136729,0.139684,-0.054157,-0.001634,0.007004,-0.004269,0"#
    private static let defaultV9BundlePart1: String = #".008711,0.23429,0.209273,-0.092375,0.061268,-0.052305,-0.053757,-0.059368,-0.117691,0.164841,-0.105346,-0.038442,0.180269,-0.046602,-0.073361,0.120261,0.163206,-0.065765,-0.009805,0.023348,-0.011369,-0.000518,0.000518,-0.004474,-0.056761,0.045616,0.248889,0.276832,0.272965,-0.020856,0.027516,0.247181,-0.065087,0.041561,0.08931,-0.012361,-0.0079,0.014485,0.023135,-0.004897],[0.220193,0.049796,-0.036478,-0.031014,0.001912,0.250052,0.240565,-0.040159,0.024406,-0.024396,-0.008489,-0.013184,0.187226,0.176315,-0.091078,0.057328,-0.034966,-0.031682,0.02639,0.224988,0.170482,-0.03672,0.022234,-0.024957,-0.012028,0.000979,0.203682,0.17493,-0.029473,0.024145,-0.00063,-0.004923,0.012744,0.213867,0.20674,-0.038836,0.028124,-0.02815,-0.027842,-0.013619,0.210752,0.189034,-0.090811,0.067313,-0.041006,-0.038866,-0.054925,-0.109044,0.15264,-0.098694,-0.028336,0.155619,-0.048118,-0.070167,0.118424,0.134326,-0.057163,-0.009391,0.01004,-0.015962,-0.000979,0.000979,-0.004621,-0.058383,0.038707,0.244566,0.262362,0.278887,-0.023596,0.012824,0.24576,-0.061198,0.028364,0.066922,-0.013083,-0.011964,0.001912,0.012347,-0.004005],[0.190094,0.053039,-0.022563,-0.01295,0.040474,0.312066,0.317722,-0.059,0.045374,-0.017973,-0.018493,-0.035725,0.183479,0.158711,-0.098382,0.023446,-0.02684,-0.025184,-0.009737,0.128326,0.122011,-0.025296,0.008656,-0.014254,0.000464,-0.014265,0.161073,0.165596,-0.037183,0.020184,0.024221,0.008818,0.028676,0.212777,0.21022,-0.041853,-0.002314,-0.01321,-0.007818,-0.01793,0.228956,0.208724,-0.085929,0.039266,-0.038579,-0.028653,-0.053499,-0.086291,0.13199,-0.107282,0.019808,0.081713,-0.031694,-0.055623,0.087691,0.155911,-0.02957,-0.011447,0.033329,0.002973,0.014265,-0.014265,-0.004007,-0.032628,0.028137,0.265738,0.276551,0.275377,0.000271,0.031732,0.260405,-0.062384,0.015974,0.090282,-0.010966,-0.004303,0.040474,0.039935,-0.006658],[0.172243,0.051177,0.011188,-0.06769,0.026999,0.2948,0.304884,-0.037385,0.034006,-0.03335,-0.02135,-0.024054,0.178822,0.1614,-0.097159,0.031017,-0.026199,-0.021834,-0.005975,0.142826,0.126556,-0.046319,-0.000926,-0.002423,0.007412,-0.014203,0.182802,0.173031,-0.028696,0.015004,0.010121,0.001444,0.007608,0.183676,0.167181,-0.000537,0.014222,-0.008343,-0.000827,0.003288,0.263024,0.250394,-0.087713,0.038986,-0.04141,-0.035609,-0.064309,-0.085424,0.143329,-0.111833,-0.008337,0.135262,-0.058363,-0.058511,0.116243,0.137842,-0.028586,0.003004,0.034481,-0.017094,0.014203,-0.014203,-0.012662,-0.031988,0.002888,0.248881,0.280929,0.243142,-0.014523,0.027177,0.280594,-0.056977,0.021096,0.083561,-0.011025,-0.015328,0.026999,0.033111,0.00614]],"lateral_shoulder_raises":[[-0.153523,-0.252475,-0.055508,0.412586,0.008336,0.056716,0.05571,0.273923,-0.134465,-0.062046,0.03461,0.032168,0.041473,0.024985,0.23383,-0.027951,-0.107266,0.096215,-0.094326,-0.065476,-0.062597,0.041804,0.033685,0.010894,-0.020879,-0.056657,-0.022559,-0.019097,0.177481,-0.050272,-0.076816,0.040206,-0.035164,-0.003484,-0.003866,0.164489,-0.041683,-0.058808,0.047503,0.079236,0.027858,0.042834,0.303651,-0.025254,-0.118386,0.078329,0.04812,0.114264,-0.149416,0.182704,-0.015853,-0.170056,0.011312,0.139674,-0.154723,-0.197217,0.027114,0.024405,0.045481,-0.102142,0.056657,-0.056657,0.007352,-0.011869,0.065345,0.034049,-0.028337,-0.059804,0.294493,0.127082,0.013671,-0.022117,-0.043326,-0.047868,0.036378,0.081568,0.008336,0.027813,-0.043475],[-0.156985,-0.257079,-0.029769,0.413791,0.099646,0.13537,0.109691,0.177915,-0.175616,-0.000231,-0.007728,-0.064749,0.020507,0.011268,0.17051,-0.127767,-0.028266,0.055031,-0.078174,-0.028502,-0.021329,0.078892,-0.005035,-0.085952,0.010849,-0.043531,0.027676,0.028541,0.183734,-0.080913,-0.047982,0.009849,-0.029207,0.030315,0.032175,0.154127,-0.096554,0.006374,-0.012947,0.06309,0.070821,0.085336,0.268893,-0.103093,-0.047747,0.06121,-0.061221,0.1457,-0.05371,0.112032,0.023153,-0.161077,-0.106376,0.230817,-0.135739,-0.21741,0.058708,0.030553,0.118446,-0.046197,0.043531,-0.043531,-0.021285,0.015991,0.073008,0.054918,-0.024339,-0.045582,0.262977,0.163869,0.062717,-0.094411,-0.041699,0.039452,0.083217,0.025236,0.099646,0.093475,-0.009438],[-0.186387,-0.296604,-0.100045,0.431863,0.023847,0.0743,0.072093,0.194107,-0.154072,0.040181,-0.046964,0.013766,0.03913,0.027321,0.223554,-0.001456,-0.089766,0.028178,-0.087055,-0.048448,-0.037332,0.108377,0.030771,-0.088117,0.019522,-0.064929,-0.028299,-0.031918,0.128681,-0.070773,-0.022646,0.007806,-0.011222,0.0355,0.037252,0.154105,-0.025046,-0.042182,0.037045,0.061459,0.039899,0.057689,0.257899,-0.037067,-0.064643,0.04346,-0.073835,0.11434,-0.013363,0.201773,-0.04222,-0.145105,0.048643,0.09926,-0.148894,-0.247061,0.053064,0.101086,0.09324,-0.05482,0.064929,-0.064929,-0.009495,0.020693,0.069824,0.03927,-0.031223,-0.055871,0.331341,0.097975,0.035294,-0.044118,-0.040972,-0.100895,-0.027426,0.100828,0.023847,0.036061,-0.023699],[-0.167551,-0.3894,0.096026,0.388725,-0.000364,0.045028,0.034176,0.171836,-0.018926,-0.102764,0.105461,0.036647,0.047836,0.02776,0.173149,-0.113898,-0.059638,0.134175,-0.084759,-0.047644,-0.035331,0.059213,-0.045706,-0.062222,0.095742,-0.033761,0.02176,0.034048,0.164288,-0.067377,-0.096315,0.070208,-0.032392,0.019796,0.025264,0.152917,-0.069825,-0.06157,0.087019,0.058761,0.059857,0.068992,0.225879,-0.120349,-0.067389,0.118089,-0.053958,0.141505,-0.058303,0.121609,-5.5e-05,-0.131328,-0.085501,0.192888,-0.11669,-0.172447,0.111941,0.026445,0.049153,-0.074382,0.033761,-0.033761,-0.023855,0.084015,0.043951,0.039285,-0.022503,-0.076559,0.248071,0.209057,0.050235,-0.076889,-0.037734,-0.062812,0.055579,0.104996,-0.000364,0.024905,0.001617],[-0.156553,-0.390469,0.099228,0.41368,0.075515,0.092313,0.082966,0.187044,-0.046422,-0.101055,0.06586,-0.041067,0.027172,0.008995,0.173272,-0.167663,-0.013643,0.107315,-0.077932,-0.030778,-0.02344,0.04294,-0.056247,-0.024599,0.032319,-0.051895,0.022486,0.040611,0.152463,-0.073021,-0.090586,-0.018685,-0.029017,0.040692,0.046744,0.147447,-0.083459,-0.00999,0.031558,0.069356,0.090851,0.099721,0.240199,-0.169768,-0.008231,0.062461,-0.049971,0.146047,-0.066557,0.126213,0.004696,-0.144512,-0.114372,0.138542,-0.03302,-0.174811,0.071833,0.016664,0.104569,-0.059192,0.051895,-0.051895,-0.041583,0.044268,0.021474,0.046839,-0.018005,-0.037562,0.190332,0.197242,0.079544,-0.092038,-0.041334,0.02859,0.12028,0.092228,0.075515,0.091136,0.030475],[-0.166648,-0.358253,-0.030557,0.420537,-0.020247,0.039855,0.032497,0.171697,-0.11557,0.015622,0.021601,0.062066,0.054221,0.03425,0.231579,-0.000559,-0.121073,0.108956,-0.098353,-0.073122,-0.06212,0.04276,0.011792,-0.007033,-0.007189,-0.06775,-0.048428,-0.036645,0.150478,-0.043204,-0.046822,0.020297,-0.058098,-0.0421,-0.039235,0.133576,-0.031373,-0.030045,0.015308,0.11095,0.034536,0.047543,0.265958,-0.00533,-0.110534,0.054627,-0.045047,0.160614,-0.084253,0.19178,-0.050414,-0.120148,0.045201,0.093142,-0.139293,-0.249247,0.071358,0.087187,0.076711,-0.008904,0.06775,-0.06775,0.007866,0.052982,0.057415,0.036595,-0.02692,-0.046386,0.308644,0.102267,0.012301,-0.03273,-0.036613,-0.116239,-0.049722,0.028938,-0.020247,-0.004257,-0.044464],[-0.15812,-0.329089,-0.084477,0.429203,-0.008925,0.026717,0.023666,0.211802,-0.106622,0.016944,0.009223,0.04655,0.033277,0.018287,0.242019,0.026863,-0.107772,0.04341,-0.088177,-0.06357,-0.058964,0.041212,0.005588,-0.050533,-0.007371,-0.093524,-0.097823,-0.096776,0.080063,0.003703,-0.054886,0.008896,-0.071841,-0.075573,-0.070208,0.053483,-0.015407,0.003954,-0.019685,0.144721,0.02134,0.042256,0.283341,0.009909,-0.111644,0.062182,0.064208,0.084423,-0.142378,0.203875,-0.036842,-0.156669,0.028265,0.121098,-0.151846,-0.244752,0.048153,0.014317,0.079123,-0.09018,0.093524,-0.093524,0.019623,0.021102,0.082542,0.018432,-0.042145,-0.027027,0.276973,0.07768,-0.008723,-0.010702,-0.039565,-0.105675,-0.064685,0.000353,-0.008925,0.001341,-0.052081],[-0.140085,-0.262761,-0.184569,0.472388,0.111813,0.080731,0.093676,0.092577,-0.116944,-0.014314,0.06821,-0.092116,-0.029761,-0.027237,0.249165,-0.01978,-0.107155,0.099563,-0.042266,-0.014469,-0.011747,0.091184,-0.007536,-0.055154,0.042618,-0.11087,-0.106501,-0.102706,0.134068,-0.006206,-0.032314,0.018349,-0.015904,0.022072,0.026801,0.033387,-0.022868,-0.019365,0.028315,0.101656,0.051929,0.066493,0.273818,-0.071795,-0.103898,0.135647,0.075798,0.025308,-0.105798,0.029337,0.071712,-0.155611,0.068173,0.060454,-0.127652,-0.194566,-0.093643,-0.003973,0.126267,-0.131529,0.11087,-0.11087,-0.04173,-0.127809,0.117229,0.001505,-0.021231,-0.063563,0.164965,-0.044939,0.03589,-0.064453,-0.006089,-0.164995,0.020362,-0.022137,0.111813,0.126274,0.027978]],"lunges":[[-0.001384,0.2192,-0.163407,-0.182016,0.128294,-0.154304,-0.150089,0.032203,-0.013511,-0.02081,0.078912,-0.136354,-0.171473,-0.152202,-0.200912,0.109536,-0.044674,0.076903,0.023116,-0.098224,-0.087281,0.009385,-0.028261,0.007502,0.009868,0.067781,-0.123075,-0.122871,0.079884,0.013312,-0.039801,0.017285,0.001899,-0.114322,-0.107339,-0.065273,0.056293,-0.017415,0.046415,-0.054251,-0.194635,-0.19474,-0.232161,0.188126,-0.060621,0.013633,0.013426,-0.031891,0.011727,0.09709,0.009471,-0.121289,0.020594,0.003709,-0.023572,-0.110471,0.077001,-0.036099,0.110571,-0.066936,-0.067781,0.067781,0.023931,0.025499,-0.003181,-0.193406,-0.182668,-0.15931,-0.231174,-0.161491,-0.205124,-0.057625,-0.029186,-0.209932,-0.084926,-0.161487,0.128294,0.171009,-0.058292],[0.016451,0.221646,-0.197745,-0.183484,0.122669,-0.158233,-0.154765,0.123022,0.013643,-0.009665,0.047178,-0.148688,-0.17271,-0.153098,-0.238082,0.165929,0.019991,0.011761,0.064875,-0.090841,-0.081471,0.007845,-8.9e-05,0.02438,0.034483,0.065492,-0.107305,-0.109932,0.072783,0.029244,-0.059245,0.05154,-0.029154,-0.117453,-0.112082,-0.021321,0.01895,0.004838,0.030656,-0.021141,-0.175731,-0.182739,-0.198002,0.113136,-0.02785,0.014168,0.013323,-0.006954,-0.009045,0.177849,-0.039627,-0.12373,0.013742,-0.002703,-0.010395,-0.099819,0.061674,-0.033966,0.087837,-0.008325,-0.065492,0.065492,-0.035589,0.072555,0.034591,-0.19364,-0.179824,-0.150374,-0.222269,-0.216085,-0.187269,0.002463,-0.026942,-0.181561,-0.042982,-0.191706,0.122669,0.169776,0.016668],[0.007686,0.222142,-0.196814,-0.182428,0.106215,-0.153578,-0.148186,0.030907,-0.027626,0.007696,0.07747,-0.110742,-0.164034,-0.14876,-0.186539,0.096852,0.019861,0.023228,0.014126,-0.095572,-0.085041,-0.005626,-0.008615,-0.009205,0.007804,0.154248,-0.098915,-0.09556,0.083201,-0.002534,-0.072048,0.030871,-0.012109,-0.111587,-0.106335,-0.060496,0.057195,-0.031034,-0.032815,-0.106873,-0.192772,-0.197063,-0.201439,0.138781,-0.047038,-0.040655,0.03232,-0.060158,0.014316,0.084102,0.012695,-0.112824,0.008424,-0.012218,0.004506,-0.090437,0.115619,-0.034854,0.052617,0.021259,-0.154248,0.154248,0.018748,0.092498,-0.016784,-0.188089,-0.177409,-0.151963,-0.217328,-0.200983,-0.197904,-0.041409,-0.03029,-0.205063,-0.14499,-0.163184,0.106215,0.142451,-0.049932],[0.005613,0.220071,-0.195063,-0.184167,0.076896,-0.161176,-0.159156,0.08595,-0.011374,-0.020637,0.049822,-0.097419,-0.164787,-0.145426,-0.204059,0.123671,-0.021923,-0.022006,0.050506,-0.090538,-0.080504,0.029168,-0.006544,-0.041683,0.038054,0.091699,-0.100766,-0.101413,0.063064,-0.014837,-0.041354,0.023196,-0.003058,-0.10306,-0.095916,-0.021602,0.042074,-0.059941,-0.041623,-0.067715,-0.180097,-0.184868,-0.217668,0.148005,-0.090938,-0.043964,0.042577,-0.012158,-0.037337,0.147818,-0.038619,-0.093017,0.016605,-0.050524,0.036119,-0.12892,0.106463,-0.034401,0.055348,0.051387,-0.091699,0.091699,-0.02513,0.085717,0.030149,-0.191082,-0.180608,-0.152197,-0.213473,-0.273671,-0.187494,-0.055351,-0.024917,-0.205963,-0.118768,-0.184128,0.076896,0.115846,0.0127],[0.003986,0.213938,-0.189151,-0.160775,0.068772,-0.162004,-0.159287,0.061569,0.008575,-0.04621,0.018365,-0.078515,-0.162477,-0.145468,-0.159628,0.13149,-0.074451,-0.002099,0.025057,-0.095363,-0.086835,0.032195,-0.016568,-0.043701,0.034265,0.075919,-0.11976,-0.117183,0.08454,0.036836,-0.084202,0.01258,-0.035332,-0.120238,-0.115922,-0.003031,0.00724,-0.036111,-0.030998,-0.022956,-0.186541,-0.190006,-0.173497,0.127442,-0.081011,-0.055328,0.0719,-0.033312,-0.052347,0.206378,-0.061738,-0.116357,0.133848,-0.074282,-0.05185,-0.111364,0.100375,-0.032836,0.077857,0.082198,-0.075919,0.075919,0.016148,0.05821,0.03996,-0.190382,-0.17677,-0.158594,-0.20174,-0.292512,-0.19909,-0.03997,-0.026845,-0.188418,-0.091156,-0.170861,0.068772,0.093723,-0.046255],[0.012574,0.225434,-0.214068,-0.159726,0.097391,-0.162996,-0.163953,0.02237,0.061312,-0.00627,0.012892,-0.119199,-0.172547,-0.150802,-0.205713,0.177802,-0.017038,-0.037326,0.054194,-0.0926,-0.080904,0.0364,0.023612,-0.057741,0.018032,0.128371,-0.111994,-0.109446,0.05183,-0.001632,-0.003559,-0.008975,-0.008357,-0.119107,-0.110426,-0.033913,0.066333,-0.052692,-0.059509,-0.090682,-0.199339,-0.201899,-0.205238,0.12598,-0.027713,-0.043336,0.00401,-0.005715,0.000311,0.169764,-0.05917,-0.081225,0.042914,-0.022231,-0.018257,-0.018009,0.039484,-0.033746,0.072868,0.056924,-0.128371,0.128371,0.020307,-0.000402,0.013956,-0.196789,-0.180096,-0.162093,-0.213579,-0.20181,-0.206725,-0.032556,-0.031221,-0.186647,-0.100682,-0.150023,0.097391,0.133637,-0.052347],[0.01355,0.224268,-0.165797,-0.156082,0.121712,-0.160905,-0.160955,0.051684,-0.016962,-0.015399,0.067109,-0.131779,-0.177582,-0.158818,-0.208537,0.144294,0.0078,0.069819,0.027584,-0.098164,-0.085198,0.018123,-0.016438,-0.023425,0.036404,0.085624,-0.113774,-0.112134,0.074768,-0.032945,-0.039063,0.048307,-0.032571,-0.125129,-0.119535,-0.03682,0.008833,0.015683,-0.009719,-0.033236,-0.192629,-0.201159,-0.227096,0.179544,-0.06893,-0.007127,-0.013065,0.077642,-0.050451,0.091563,-0.003813,-0.092362,0.055986,-0.0357,-0.016919,-0.046482,0.03892,-0.037224,0.095002,0.14204,-0.085624,0.085624,-0.000735,0.013706,-0.02512,-0.200414,-0.181656,-0.158417,-0.227326,-0.167882,-0.204548,-0.015047,-0.022255,-0.195151,-0.060576,-0.178599,0.121712,0.161546,-0.03243],[0.005542,0.208348,-0.172408,-0.114695,0.150902,-0.138636,-0.142481,0.006665,-0.005521,0.003032,0.075514,-0.159517,-0.169515,-0.152075,-0.197317,0.066781,0.031186,0.05751,0.025171,-0.091733,-0.081107,-0.016724,-0.017753,0.049159,-0.025593,0.124546,-0.112088,-0.106331,-0.004567,-0.038868,0.046966,0.007682,0.015441,-0.110572,-0.10571,-0.079979,0.02698,-0.010901,0.051512,-0.111747,-0.196415,-0.198744,-0.283072,0.163327,0.028211,0.007358,0.114629,-0.065333,-0.073216,0.046842,0.020629,-0.086266,0.090202,-0.07132,-0.013042,0.040204,0.142727,-0.036838,0.126105,-0.014304,-0.124546,0.124546,0.055388,0.128388,-0.0239,-0.183325,-0.165695,-0.165221,-0.229203,-0.130945,-0.20209,-0.044185,0.095994,-0.123114,0.029455,-0.078488,0.150902,0.166496,-0.082734]],"pushups":[[-0.017624,0.15078,-0.164646,-0.038479,-0.14514,-0.173355,-0.176592,-0.182355,0.116449,0.075601,-0.010759,0.130842,-0.105157,-0.096758,-0.167372,-0.046466,0.156894,-0.043053,0.028541,-0.074609,-0.066967,-0.037596,-0.00178,0.076666,-0.015391,-0.046516,-0.088,-0.090706,-0.043019,0.007762,0.095337,-0.016475,-0.036027,-0.071298,-0.067274,-0.038695,-0.025701,0.091022,-0.026819,0.072278,-0.075628,-0.062232,-0.183252,0.018309,0.162132,-0.052292,-0.106265,0.056004,0.071695,-0.220182,0.005685,0.228127,-0.094228,0.07766,0.010373,0.142968,-0.290573,-0.027146,-0.180847,-0.050522,0.046516,-0.046516,-0.107967,-0.128403,-0.087132,-0.146023,-0.12264,-0.070453,-0.161227,0.079346,-0.091801,0.203989,0.064061,0.106812,0.020324,-0.167,-0.14514,-0.153631,0.208325],[-0.012554,0.149552,-0.161751,-0.035783,-0.155722,-0.176962,-0.173521,-0.166359,0.127007,0.069372,-0.008394,0.140629,-0.105535,-0.097569,-0.145072,-0.054643,0.192928,-0.059752,0.030044,-0.073064,-0.066134,-0.033839,0.008466,0.076725,-0.005748,-0.046305,-0.090462,-0.089453,-0.046482,-0.004936,0.104068,-0.010295,-0.033182,-0.069327,-0.066101,-0.032771,0.004088,0.096586,-0.01858,0.069243,-0.085975,-0.075252,-0.162703,0.019352,0.188063,-0.055228,-0.102714,-0.052821,0.158885,-0.21804,-0.039443,0.303787,-0.086668,0.022239,0.06021,0.022033,-0.204082,-0.025885,-0.203181,-0.006668,0.046305,-0.046305,-0.101687,-0.099547,-0.039159,-0.146551,-0.131313,-0.078065,-0.146549,0.080545,-0.100982,0.156331,0.078628,0.130362,0.031399,-0.180414,-0.155722,-0.175509,0.189929],[-0.012591,0.168673,-0.181577,-0.055101,-0.177753,-0.199447,-0.196964,-0.174579,0.133624,0.024469,-0.012204,0.159555,-0.118535,-0.109512,-0.09509,-0.062279,0.119394,-0.042757,0.036559,-0.081468,-0.073671,-0.00253,-0.036062,0.049352,-0.023437,-0.06158,-0.118467,-0.117637,-0.04966,-0.014467,0.029183,-0.033124,-0.036308,-0.084389,-0.078777,-0.008387,-0.020982,0.044302,-0.040109,0.084192,-0.108289,-0.102297,-0.140888,0.028529,0.115321,-0.029502,-0.040877,-0.021858,0.063932,-0.181576,-0.008673,0.211214,0.008095,0.003749,-0.011624,0.031977,-0.313033,-0.027528,-0.230132,-0.015351,0.06158,-0.06158,-0.09774,-0.091201,-0.050839,-0.164192,-0.148418,-0.099493,-0.152863,0.109775,-0.126175,0.201118,0.056694,0.0791,0.061797,-0.178278,-0.177753,-0.201103,0.160966],[-0.017943,0.162146,-0.128113,-0.056131,-0.165914,-0.191772,-0.192115,-0.167533,0.118194,0.048882,-0.002576,0.152585,-0.115988,-0.107123,-0.087575,-0.082313,0.145675,-0.065932,0.025581,-0.082102,-0.0733,-0.012487,-0.006967,0.070099,-0.033694,-0.056437,-0.108688,-0.109333,-0.046113,0.001764,0.069911,-0.032255,-0.03483,-0.079175,-0.081186,-0.039812,0.010344,0.076789,-0.030378,0.07873,-0.100148,-0.095199,-0.134057,0.007032,0.117553,-0.042712,-0.012391,0.012816,0.003095,-0.185011,-0.0131,0.222576,-0.014487,-0.002271,0.016234,0.109124,-0.343135,-0.025454,-0.177905,-0.030872,0.056437,-0.056437,-0.102184,-0.107753,-0.088652,-0.16094,-0.140586,-0.103078,-0.157923,0.110198,-0.117299,0.20621,0.122691,0.096071,0.055427,-0.183614,-0.165914,-0.179078,0.173591],[-0.019528,0.183847,-0.201724,-0.047367,-0.192988,-0.213544,-0.210541,-0.106609,0.156678,-0.002917,-0.000775,0.163407,-0.120652,-0.113082,-0.042662,-0.122959,0.139284,-0.090035,0.062636,-0.077334,-0.071061,-0.007738,-0.019304,0.057235,-0.021296,-0.049343,-0.109119,-0.108746,-0.011115,-0.016948,0.053542,-0.05139,-0.021591,-0.078703,-0.078558,-0.024983,0.005216,0.027684,-0.018682,0.05989,-0.110199,-0.100987,-0.068741,-0.019549,0.088708,-0.062752,-0.018825,-0.000799,0.021681,-0.129852,-0.002543,0.144725,-0.049947,-0.00349,0.051496,-0.01047,-0.23055,-0.024624,-0.237876,-0.033112,0.049343,-0.049343,-0.100877,-0.109663,-0.031145,-0.169407,-0.156315,-0.087373,-0.15843,0.13721,-0.126007,0.268476,0.094554,0.120259,0.06357,-0.195576,-0.192988,-0.220417,0.158399],[-0.015344,0.166846,-0.189353,-0.066981,-0.169834,-0.188379,-0.184162,-0.1435,0.120315,0.060269,-0.006188,0.149165,-0.106375,-0.099618,-0.131233,-0.101463,0.20193,-0.047507,0.042595,-0.071861,-0.065014,-0.030034,-0.055662,0.114057,-0.012599,-0.0561,-0.098028,-0.10018,-0.06115,0.01093,0.097003,-0.038188,-0.029456,-0.066851,-0.060662,-0.0212,-0.030662,0.096926,-0.025011,0.073046,-0.081096,-0.06527,-0.151869,-0.02433,0.183439,-0.050202,-0.103076,0.037733,0.083439,-0.201538,0.007658,0.204569,-0.07772,-0.033071,0.108602,-0.023391,-0.160753,-0.026938,-0.212848,-0.032535,0.0561,-0.0561,-0.107993,-0.091557,-0.019937,-0.150054,-0.137991,-0.086198,-0.155086,0.118068,-0.097151,0.220515,0.054365,0.130929,0.02636,-0.160475,-0.169834,-0.193111,0.199605],[-0.010194,0.131601,-0.097307,-0.025846,-0.175155,-0.197539,-0.190131,-0.219524,0.123063,0.059706,0.008077,0.171253,-0.125016,-0.113877,-0.106472,-0.056584,0.103029,0.047762,0.003253,-0.093432,-0.084419,-0.017385,-0.017217,0.03776,0.000622,-0.015802,-0.102053,-0.099341,-0.085554,0.020243,0.031438,0.003154,-0.042881,-0.093209,-0.090211,-0.062573,-0.004347,0.043743,0.025557,0.055482,-0.117756,-0.111296,-0.182457,0.037798,0.114119,0.02008,-0.020972,-0.011967,0.033431,-0.196217,-0.026504,0.257846,-0.106533,0.121155,-0.022629,0.00429,-0.184434,-0.027576,-0.265069,-0.040651,0.015802,-0.015802,-0.103364,-0.040783,-0.010786,-0.169382,-0.152673,-0.134488,-0.169813,0.129898,-0.133028,0.120435,0.141914,0.069127,0.043617,-0.138656,-0.175155,-0.208626,0.206452],[-0.009462,0.177126,-0.234889,-0.104772,-0.166023,-0.188179,-0.184928,-0.17015,0.128871,0.033826,0.033416,0.160064,-0.117219,-0.108134,-0.11398,-0.078395,0.118092,0.044752,0.008366,-0.08452,-0.075349,-0.021604,-0.014666,0.041665,0.006003,-0.050937,-0.109363,-0.10623,-0.048113,0.017195,0.060255,-0.004325,-0.042323,-0.087602,-0.082781,-0.065826,-0.009328,0.04791,-0.001708,0.082047,-0.111594,-0.108453,-0.140338,-0.028456,0.120014,0.029156,-0.050704,0.010537,0.047766,-0.171386,0.022835,0.145761,-0.089026,0.088282,-0.005557,0.038563,-0.377758,-0.025064,-0.235528,-0.061273,0.050937,-0.050937,-0.090739,-0.084518,-0.011712,-0.159842,-0.146528,-0.115023,-0.158417,0.10582,-0.128311,0.106991,0.014127,0.090645,0.030195,-0.122591,-0.166023,-0.193777,0.153435]],"situps":[[-0.140668,-0.237899,0.380398,-0.093549,-0.162566,-0.117271,-0.111489,0.084553,-0.034138,0.033937,-0.020391,0.198555,0.083389,0.080136,0.157968,-0.071127,-0.027418,0.018428,-0.089496,-0.078564,-0.070929,0.008216,-0.033235,0.026223,-0.021705,-0.085925,-0.112826,-0.11137,-0.007963,-0.019562,0.017441,-0.047638,-0.071799,-0.092729,-0.091506,0.036455,-0.009355,0.026321,-0.00648,0.138811,-0.010377,-0.021937,0.206283,-0.070754,-0.030129,0.014193,-0.015132,0.077533,-0.048053,0.115756,-0.017619,-0.094654,-0.000338,0.007809,-0.00772,-0.051541,0.09941,0.024832,-0.128952,-0.050994,0.085925,-0.085925,0.065061,0.043625,-0.073678,0.025417,-0.0185,-0.132961,0.227211,0.15194,-0.03798,-0.119109,-0.02438,-0.012644,0.005193,0.43616,-0.162566,-0.221017,-0.092356],[-0.154174,-0.153049,0.328848,-0.037562,-0.171635,-0.123675,-0.122476,0.171525,-0.154273,0.061465,-0.029612,0.207481,0.082089,0.080822,0.181736,-0.046039,-0.031769,0.004441,-0.089467,-0.077828,-0.068059,0.04688,-0.031127,0.003525,-0.026146,-0.08651,-0.11243,-0.109348,-0.029938,-0.014208,0.023411,-0.017535,-0.070813,-0.091279,-0.088512,0.042634,0.005999,0.001001,0.000373,0.138267,-0.013296,-0.017784,0.213315,-0.061706,-0.032912,-0.007361,0.033612,0.034175,-0.06614,0.106889,0.004461,-0.123223,-0.022518,0.017317,0.003758,-0.054801,0.074626,0.041828,-0.156827,0.007051,0.08651,-0.08651,0.064278,0.029976,-0.031026,0.021728,-0.019319,-0.137576,0.237897,0.162339,-0.040781,-0.106946,-0.023854,0.011512,0.006734,0.426401,-0.171635,-0.238755,-0.092439],[-0.154968,-0.084909,0.27467,-0.049751,-0.167926,-0.121696,-0.112884,0.161038,-0.129735,0.034519,-0.012987,0.205095,0.074121,0.063204,0.19052,-0.032856,-0.047,-0.004846,-0.092433,-0.086842,-0.077976,0.012445,-0.006983,0.001574,-0.011346,-0.079027,-0.10724,-0.106828,-0.073876,-0.0109,0.016651,-0.006516,-0.071253,-0.098261,-0.097348,0.054788,0.013318,-0.031458,-0.000874,0.132934,-0.034708,-0.039601,0.215795,-0.041753,-0.034426,-0.01239,0.023413,0.062527,-0.078505,0.10917,0.002189,-0.121762,0.009993,-0.000453,-0.009117,-0.089684,0.039324,0.022666,-0.181384,-0.069146,0.079027,-0.079027,0.088169,0.003007,-0.041143,0.01593,-0.025296,-0.156345,0.253713,0.16603,-0.060077,-0.102708,-0.021146,0.02611,0.008737,0.463695,-0.167926,-0.220526,-0.109572],[-0.156742,-0.078427,0.279055,-0.01528,-0.168309,-0.114878,-0.108023,0.168407,-0.131849,0.038706,-0.00991,0.20329,0.080031,0.070922,0.188395,-0.058197,-0.028686,-0.013018,-0.087335,-0.078027,-0.068397,0.067506,-0.05132,0.003247,-0.015146,-0.085532,-0.116924,-0.117807,-0.0125,-0.019093,0.055542,-0.040482,-0.071982,-0.098841,-0.098823,2.2e-05,-0.00587,0.008296,-0.029957,0.138692,-0.026085,-0.029247,0.216441,-0.078924,-0.030946,0.010168,0.0094,0.004948,-0.014635,0.101353,0.003287,-0.115212,-0.020048,-0.014913,0.034588,-0.062069,-0.031509,0.001172,-0.172888,-0.058909,0.085532,-0.085532,0.08267,-0.080192,-0.050881,0.021303,-0.017373,-0.157167,0.249898,0.175889,-0.05348,-0.089894,-0.030693,0.016567,0.006597,0.474998,-0.168309,-0.200678,-0.108546],[-0.149129,-0.108733,0.290485,-0.019584,-0.160809,-0.116,-0.105736,0.137599,-0.002728,-0.027669,0.019464,0.19621,0.07384,0.057503,0.190783,-0.01661,-0.093333,0.086415,-0.088066,-0.079433,-0.072379,0.065063,-0.030363,-0.008072,0.008497,-0.079009,-0.106291,-0.103257,-0.01091,-0.01818,0.046915,-0.014587,-0.067473"#
    private static let defaultV9BundlePart2: String = #",-0.089623,-0.088924,0.055864,0.004737,-0.024423,0.012987,0.129105,-0.034994,-0.038038,0.229217,-0.024364,-0.090259,0.07941,0.012737,0.140717,-0.132082,0.141595,-0.034952,-0.092628,-0.032945,0.097813,-0.069159,-0.111841,0.025114,0.013757,-0.146977,-0.056164,0.079009,-0.079009,0.094576,-0.007493,-0.032685,0.018291,-0.029042,-0.146605,0.242076,0.165933,-0.059688,-0.065374,0.009136,-0.014767,0.027343,0.448626,-0.160809,-0.206576,-0.112554],[-0.146926,-0.096542,0.288524,-0.043539,-0.179195,-0.140689,-0.133751,0.034525,-0.080861,0.049661,-0.030205,0.216091,0.068986,0.056096,0.147078,-0.061445,-0.018814,-0.003769,-0.092173,-0.08346,-0.072404,0.00349,0.01162,-0.00159,-0.045968,-0.077938,-0.10366,-0.105261,-0.018146,-0.020308,0.009183,-0.023816,-0.070282,-0.092002,-0.092358,0.086775,0.011265,-0.022509,-0.011391,0.131113,-0.032752,-0.031027,0.215281,-0.051116,-0.037093,0.009763,0.036415,0.025665,-0.062141,0.065312,0.012311,-0.091853,-0.041636,0.078056,-0.040473,-0.101161,0.100648,0.067565,-0.200245,-0.00043,0.077938,-0.077938,0.075392,0.055566,-0.002321,0.00832,-0.035834,-0.1579,0.248747,0.174635,-0.058214,-0.069438,-0.018444,0.040112,0.028091,0.472968,-0.179195,-0.246354,-0.101513],[-0.126078,-0.033994,0.222034,-0.069717,-0.166368,-0.12788,-0.116021,0.155063,-0.053172,-0.01249,0.013772,0.200907,0.023766,0.027566,0.199203,0.022462,-0.11142,0.084856,-0.086237,-0.080563,-0.072523,0.017993,0.015819,-0.011624,0.019998,-0.061782,-0.106606,-0.102887,0.063788,-0.036282,-0.004991,0.030163,-0.070926,-0.099834,-0.098401,0.099702,-0.0016,-0.019483,0.003491,0.119289,-0.068802,-0.074599,0.214203,0.008403,-0.101595,0.099428,0.025624,0.12839,-0.136141,0.151477,-0.027461,-0.116252,0.016309,0.005518,-0.021325,0.079553,-0.036521,-0.008551,-0.183694,-0.031258,0.061782,-0.061782,0.083976,-0.075678,-0.130841,-0.030729,-0.041616,-0.167403,0.173457,0.160189,-0.091999,-0.118358,-0.021697,-0.109359,-0.027102,0.456046,-0.166368,-0.20356,-0.108145],[-0.223965,-0.282442,0.201608,0.057813,-0.165921,-0.069526,-0.072181,0.073918,0.011529,-0.047628,0.025795,0.152739,0.082243,0.072851,0.167492,-0.007049,-0.114874,0.138718,0.025239,0.064445,0.070789,0.009877,-0.065088,0.043934,0.074972,0.08781,0.144068,0.117135,0.043993,-0.012114,-0.055897,0.037845,0.015252,0.068302,0.052209,0.096388,-0.001096,-0.030657,0.08118,-0.083192,-0.020455,-0.051062,0.179531,-0.035134,-0.083429,0.125877,0.065188,0.10438,-0.160188,0.149181,-0.027104,-0.114388,-0.000982,0.08365,-0.085223,0.008277,0.090056,0.063152,-0.137129,-0.008056,-0.08781,0.08781,0.020272,0.011114,-0.063381,0.042168,0.012331,-0.082449,0.33037,0.0465,0.024641,-0.047632,0.008434,-0.149618,-0.005865,0.404738,-0.165921,-0.203483,-0.05058]],"squats":[[-0.040543,-0.422915,-0.211319,0.437196,0.139338,-0.042302,-0.042024,-0.033841,-0.042244,0.088202,-0.058396,-0.117697,-0.100608,-0.087455,-0.029337,-0.082277,0.080546,-0.007786,-0.045886,-0.06088,-0.053852,-0.078331,0.06117,0.046182,0.01081,-0.045593,-0.100239,-0.093373,-0.108443,0.068173,0.036953,0.008507,0.133707,-0.047622,-0.049774,-0.033331,0.006333,0.013598,0.018275,-0.09975,-0.121605,-0.124966,0.001341,-0.079809,0.044919,0.004358,-0.097898,0.118886,0.009687,-0.086395,-0.002969,0.098496,-0.027658,0.02729,-0.001586,0.096239,0.279354,-0.011201,0.120112,-0.071264,0.045593,-0.045593,0.174153,0.255799,-0.106945,-0.080205,-0.064904,-0.095979,-0.102818,0.080904,-0.124912,-0.050038,0.090926,0.054471,0.0743,0.011975,0.139338,0.057469,-0.112888],[-0.053696,-0.388169,-0.16531,0.478396,0.068059,-0.099222,-0.090349,-0.100169,-0.010281,0.055973,0.006039,-0.063518,-0.107983,-0.093674,0.02588,-0.050576,-0.004449,0.09296,-0.008328,-0.0491,-0.038847,0.019243,-0.062642,0.050549,-0.012931,0.103902,0.05837,0.070604,0.07616,0.010051,-0.063923,0.097105,0.054258,-0.044089,-0.044409,-0.021112,0.021433,0.020855,-0.003448,-0.134987,-0.113393,-0.117031,0.058248,-0.043143,-0.019367,0.103647,-0.128778,0.183704,-0.01014,-0.069642,0.049734,-0.010671,-0.027164,0.040006,-0.015157,0.016511,0.360581,-0.034206,0.027326,-0.047407,-0.103902,0.103902,0.096935,0.310623,-0.049539,-0.102947,-0.09833,-0.135364,-0.093559,0.05796,-0.089671,-0.077963,-0.026796,-0.01631,0.041275,-0.017156,0.068059,-0.040588,-0.008216],[-0.031793,-0.408506,-0.317529,0.492025,0.034397,-0.113636,-0.105342,0.013648,-0.003167,-0.046729,0.049834,-0.021455,-0.108147,-0.090617,0.105306,-0.018361,-0.056787,0.077011,-0.029078,-0.071197,-0.066197,-0.033059,0.051317,0.018115,0.030223,-0.064527,-0.11826,-0.106499,-0.0815,-0.004027,0.029494,0.055272,0.035128,-0.083676,-0.079456,0.012045,0.035776,-0.038737,0.047705,0.014366,-0.115631,-0.120952,0.094806,-0.042364,-0.051066,0.108154,-0.059686,0.203678,-0.103987,0.054294,0.026671,-0.104758,-0.016416,0.086626,-0.073487,0.05774,0.193022,-0.033262,0.066904,0.05601,0.064527,-0.064527,0.080777,0.193942,-0.098701,-0.121903,-0.122885,-0.143466,-0.093171,0.061183,-0.131735,-0.073094,0.02832,-0.049454,0.043992,0.019235,0.034397,0.006558,-0.046672],[-0.021953,-0.452355,-0.295433,0.500155,0.119789,-0.063684,-0.054859,0.028528,-0.022598,0.050916,-0.01022,-0.10837,-0.123106,-0.106819,0.060366,-0.025502,-0.002987,0.03886,-0.022663,-0.06045,-0.055218,0.000208,-0.028868,0.045053,-0.031688,-0.06089,-0.124415,-0.116571,-0.064768,0.019834,0.009525,0.008123,0.055367,-0.066301,-0.065052,0.062728,-0.049489,-0.018638,0.008415,-0.008869,-0.136665,-0.145829,0.042862,-0.053302,0.000638,0.058795,-0.110352,0.138741,0.006955,0.02822,-0.017994,0.000594,0.001298,0.058077,-0.061067,0.042167,0.185093,-0.036011,0.114744,-0.045181,0.06089,-0.06089,0.146168,0.162286,-0.073829,-0.105716,-0.102149,-0.127476,-0.11984,0.077247,-0.148215,-0.082701,-0.030092,-0.010681,0.046904,0.030957,0.119789,0.063027,-0.101665],[-0.022003,-0.432266,-0.260322,0.457893,0.124511,-0.088307,-0.079194,-0.00387,0.008669,-0.047157,0.004522,-0.105986,-0.124871,-0.109011,0.07603,-0.021296,-0.021213,0.060214,-0.039102,-0.075451,-0.069125,0.005032,-0.002176,-0.038583,0.00976,-0.045659,-0.123742,-0.12217,-0.114069,0.113504,0.022149,0.032371,0.077895,-0.078223,-0.07563,0.036406,-0.004791,-0.025867,0.020896,-0.043367,-0.142404,-0.147045,0.036519,-0.005556,-0.023604,0.090298,-0.02863,0.081063,-0.035945,0.077181,0.004565,-0.091297,0.030834,0.013549,-0.043528,0.05736,0.235895,-0.030779,0.109061,-0.004756,0.045659,-0.045659,0.176845,0.194108,-0.064134,-0.121977,-0.107745,-0.12921,-0.133883,0.084795,-0.153959,-0.0602,-0.023445,-0.042735,-0.013488,-0.019006,0.124511,0.082277,-0.104107],[-0.010338,-0.409828,-0.290321,0.452042,0.143744,-0.043552,-0.043779,0.001959,0.016274,0.00709,0.036637,-0.1477,-0.130479,-0.119249,0.034669,-0.029814,0.00337,0.018632,0.014049,-0.048902,-0.040329,0.022972,-0.034203,-0.003652,0.037737,-0.049081,-0.122147,-0.118701,-0.092565,0.077398,0.006859,0.036023,0.111215,-0.053719,-0.05051,0.061961,-0.034561,-0.007556,0.048556,-0.074355,-0.150312,-0.156785,0.049812,-0.033613,-0.001292,0.055459,-0.083042,0.099537,0.009312,-0.020062,0.019008,-0.011162,-0.0044,0.050431,-0.047728,0.052141,0.247117,-0.034334,0.11315,0.003311,0.049081,-0.049081,0.169042,0.234833,-0.027268,-0.103222,-0.086423,-0.114118,-0.138282,0.03408,-0.15497,-0.078797,-0.02049,-0.016005,0.015911,-0.042533,0.143744,0.119588,-0.115338],[-0.039655,-0.238311,-0.2798,0.491378,-0.043572,-0.10219,-0.094768,-0.012075,-0.06024,-0.059433,0.02978,0.064105,-0.063916,-0.051351,0.073704,-0.128095,-0.018456,0.05705,-0.049416,-0.075768,-0.06368,-0.09724,0.021416,0.05526,0.04027,-0.006976,0.042913,0.072723,-0.014722,-0.028412,-0.046902,0.032511,-0.038305,-0.034833,-0.026164,0.088858,-0.065878,-0.018251,0.030674,0.044048,0.009527,0.016688,0.261471,-0.187911,-0.013543,0.108898,-0.114797,0.274015,-0.101391,-0.020845,0.089206,-0.131607,-0.097163,0.179401,-0.091612,0.012492,0.214684,-0.034922,0.004727,-0.054679,0.006976,-0.006976,-0.102583,0.165735,-0.083706,-0.101242,-0.087032,-0.127385,-0.059376,0.056399,0.001109,-0.143649,0.074781,0.018902,0.144273,-0.054889,-0.043572,-0.006697,0.141281],[-0.028921,-0.060611,-0.088833,0.312421,-0.105156,-0.124329,-0.119437,-0.219118,0.092571,-0.039478,-0.050576,0.094459,-0.062534,-0.04813,-0.011359,-0.105765,0.039388,0.007975,0.021467,-0.03659,-0.026815,-0.030581,-0.07317,0.018241,0.016344,0.21199,0.24249,0.256776,0.034439,-0.044165,-0.039852,-0.012833,-0.053977,-0.01042,-0.025457,0.023704,0.001229,-0.006368,-0.003967,-0.109198,0.026145,0.036547,0.18753,-0.200711,0.063733,0.000574,0.002455,0.146771,-0.125677,-0.142317,0.069241,0.034162,0.004363,0.053672,-0.05947,0.017274,0.22368,-0.027453,-0.051603,-0.032927,-0.21199,0.21199,-0.16072,0.175624,-0.050172,-0.099941,-0.076555,-0.138388,-0.075419,-0.041001,0.064504,-0.079709,-0.032226,0.090042,0.118338,-0.000815,-0.105156,-0.131426,0.316939]],"tricep_extensions":[[-0.119045,-0.227757,0.397111,0.048452,-0.177718,-0.134318,-0.132193,0.031474,-0.041587,-0.0339,0.026401,0.20227,0.029274,0.025554,0.171004,-0.180549,-0.008236,0.105252,-0.063292,-0.052618,-0.041655,0.045478,-0.082657,-0.010103,0.069367,-0.044139,-0.043279,-0.039021,0.097139,-0.081755,-0.037747,0.012483,-0.056131,-0.051129,-0.047659,0.08476,-0.070563,0.003837,0.018325,0.090734,-0.00308,-0.010591,0.21786,-0.17006,0.000194,0.067126,-0.128398,0.30105,-0.108855,0.054869,0.054286,-0.153095,-0.148696,0.209165,-0.072849,-0.132673,0.04906,0.034751,0.013982,-0.047711,0.044139,-0.044139,-0.026671,0.021309,-0.100891,-0.030712,-0.076916,-0.018434,0.149176,0.175555,-0.021966,-0.128439,-0.003339,0.074279,0.11391,-0.087594,-0.177718,-0.195453,0.000517],[-0.130104,-0.207074,0.382429,0.07256,-0.191632,-0.150378,-0.151226,-0.113985,0.020047,0.001214,0.036756,0.213276,0.020953,0.020551,0.178734,-0.156652,-0.03018,0.104956,-0.056963,-0.045954,-0.037412,0.03541,-0.054863,-0.042285,0.048682,-0.06984,-0.066955,-0.057862,0.067066,-0.038341,-0.066478,0.087462,-0.055047,-0.047327,-0.052593,0.02805,-0.039812,-0.01209,0.018855,0.109484,0.001912,0.003131,0.233894,-0.156411,-0.039214,0.121028,-0.081341,0.208898,-0.084189,-0.05325,0.109427,-0.131527,-0.1232,0.183616,-0.070983,-0.126525,0.145628,0.033249,0.001201,-0.047422,0.06984,-0.06984,-0.041481,0.107478,-0.025948,-0.041894,-0.085041,0.032585,0.158118,0.137541,-0.020123,-0.106998,-0.002999,0.000687,0.120212,-0.170407,-0.191632,-0.242375,0.018146],[-0.12511,-0.27491,0.371039,0.169242,-0.183157,-0.145549,-0.140775,-0.024388,-0.062165,-0.015202,0.005655,0.217311,0.015435,0.016461,0.168915,-0.21955,0.02985,0.054152,-0.0859,-0.075656,-0.06816,-0.03613,-0.005819,-0.021873,0.03122,-0.061121,-0.048222,-0.036942,0.05114,-0.085295,-0.017209,0.000186,-0.078987,-0.081787,-0.082527,-0.053011,-0.004619,0.010701,-0.001156,0.126915,0.012383,0.006757,0.22913,-0.203876,0.025335,0.039293,-0.121142,0.206474,-0.037736,0.047535,0.060691,-0.156237,-0.077815,0.105801,-0.034355,-0.141626,0.102135,0.004797,-0.000749,-0.108523,0.061121,-0.061121,-0.057148,0.090933,-0.052517,-0.049379,-0.094455,-0.006565,0.112729,0.159718,-0.013411,-0.126654,-0.0314,0.108059,0.123375,-0.143959,-0.183157,-0.200639,0.040982],[-0.1155,-0.208524,0.380006,0.083946,-0.193194,-0.158532,-0.15662,0.012545,0.008265,-0.029421,0.017248,0.231861,0.016914,0.013611,0.201724,-0.160867,-0.017167,0.096533,-0.096778,-0.092012,-0.081266,-0.032278,0.011962,-0.013474,0.03601,-0.061267,-0.068038,-0.05622,0.046707,-0.05413,-0.028719,0.019033,-0.081662,-0.094012,-0.097509,-0.057669,-0.033045,0.02779,0.00976,0.129727,-0.009623,-0.011254,0.213076,-0.176629,-0.000131,0.058788,-0.087565,0.275886,-0.133352,0.038955,0.0579,-0.142142,-0.056622,0.159574,-0.11007,-0.136951,0.061277,0.004632,-0.01167,-0.046682,0.061267,-0.061267,-0.033105,0.051349,-0.073542,-0.05006,-0.091203,-0.028182,0.133045,0.183864,-0.036528,-0.111257,-0.021408,0.054674,0.124904,-0.082261,-0.193194,-0.227286,0.006037],[-0.117394,-0.187756,0.339721,0.071758,-0.183714,-0.146023,-0.143956,-0.030019,0.013134,-0.020211,0.054618,0.214874,0.033191,0.02618,0.195504,-0.113738,-0.080045,0.164857,-0.078925,-0.069288,-0.059935,0.007133,-0.007203,-0.012303,0.041117,-0.021896,-0.018225,-0.010771,0.109275,-0.058981,-0.050315,0.071895,-0.069761,-0.075711,-0.077597,-0.015182,0.01182,-0.015486,0.009601,0.087317,-0.008715,-0.010399,0.23516,-0.113036,-0.063937,0.125147,-0.099358,0.301918,-0.141994,-0.046646,0.093056,-0.110378,-0.123299,0.236222,-0.125077,-0.158051,0.131341,0.023091,-0.026109,-0.068371,0.021896,-0.021896,-0.017155,0.12398,-0.033872,-0.028544,-0.074755,-0.038663,0.161844,0.154402,-0.026733,-0.085746,-0.001875,-0.013001,0.109681,-0.021402,-0.183714,-0.233623,-0.01159],[-0.136101,-0.160236,0.316658,0.116359,-0.205154,-0.160359,-0.159993,-0.077924,0.025856,-0.009106,0.040506,0.213404,0.033403,0.027788,0.2158,-0.104854,-0.098015,0.153993,-0.026134,-0.037273,-0.024633,-0.004865,-0.052518,0.001915,0.076947,-0.028577,-0.017305,-0.006175,0.102948,-0.089088,-0.043275,0.091392,-0.031053,-0.028495,-0.030908,0.052941,-0.047809,-0.011968,0.004297,0.053407,-0.016474,-0.010719,0.250119,-0.109184,-0.077608,0.12709,-0.037052,0.196347,-0.123107,-0.029675,0.090647,-0.124554,-0.114476,0.184298,-0.080053,-0.146866,0.19403,0.026116,-0.027416,-0.095665,0.028577,-0.028577,-0.019732,0.186068,-0.008829,-0.029279,-0.064937,-0.020907,0.189815,0.16912,-0.025102,-0.090547,-0.01734,-0.069788,0.075838,-0.074104,-0.205154,-0.274531,-0.0099],[-0.12359,-0.314126,0.425752,0.128974,-0.186776,-0.148283,-0.143001,0.000228,-0.013067,0.012402,-0.032874,0.20274,0.018535,0.010987,0.161482,-0.209107,0.034359,0.028,-0.043534,-0.03612,-0.022778,0.078618,-0.087942,-0.02441,0.025479,-0.066516,-0.06003,-0.052538,0.036699,-0.010374,-0.086306,-0.056711,-0.05029,-0.044328,-0.048343,0.049477,-0.064192,0.016567,0.00493,0.102116,-0.001695,-0.001156,0.245454,-0.154222,0.003494,0.02394,-0.100316,0.205727,-0.060354,0.085012,0.034741,-0.151899,-0.076577,0.118543,-0.048668,-0.189798,0.109162,0.017962,0.019664,-0.053936,0.066516,-0.066516,-0.039346,0.077768,-0.034974,-0.042787,-0.093852,-0.034132,0.130346,0.169246,-0.022256,-0.100555,-0.029434,0.079665,0.059283,-0.10752,-0.186776,-0.202628,0.015205],[-0.072808,-0.419849,0.445974,0.141484,-0.112924,-0.144936,-0.141552,-0.049696,-0.09323,0.134529,0.025914,0.118717,-0.044633,-0.042028,0.038917,-0.182699,0.141513,0.078527,-0.017306,-0.058344,-0.046826,0.067089,-0.057039,0.055523,-0.000303,-0.08696,-0.110272,-0.1119,-0.016921,0.022132,0.019637,0.029793,-0.02704,-0.029248,-0.039393,0.079604,-0.060116,0.041024,0.034514,0.094434,-0.028922,-0.036587,0.108601,-0.160053,0.124303,0.04743,-0.1186,0.234698,-0.064214,-0.138574,0.140514,-0.093031,-0.119371,0.109074,0.002127,-0.137476,-0.016345,0.010391,-0.024892,-0.031475,0.08696,-0.08696,-0.066513,-0.055059,-0.055204,-0.091104,-0.12222,-0.099413,0.000598,0.081516,-0.048517,-0.135584,-0.03715,0.103625,0.0646,-0.042944,-0.112924,-0.11162,0.079174]]},"diag_g_mu":[1.018441,0.701655,0.392386,0.34275,0.354576,0.370462,0.994569,0.18478,-0.315311,-0.068057,-0.025448,0.569442,0.491184,1.302176,0.358212,-0.275352,-0.260473,-0.053599,0.075982,0.161048,0.403766,0.140456,-0.142194,-0.094441,-0.066653,0.124926,32.376011,82.754821,0.119991,-0.216945,-0.060835,0.063095,0.133417,32.920319,85.283536,0.01562,-0.124989,-0.093007,0.039599,0.741657,90.743184,240.471498,0.225326,-0.24653,-0.243686,0.024966,0.294771,0.440632,0.264597,0.398594,0.437491,0.163916,0.287604,0.460898,0.251498,0.503161,-0.480894,0.119066,0.632202,1.196471,0.875074,0.124926,0.933696,-0.093276,0.797751,0.661133,1.226816,9.94887,0.290345,0.836234,0.745361,1.81625,0.209449,0.321245,0.280774,3.819246,-0.290849,0.53405,1.16988],"diag_g_sd":[0.409756,0.288259,0.237448,0.311064,0.23975,0.424848,1.169134,0.228894,0.213144,0.316333,0.437311,0.26104,0.504223,1.424925,0.32268,0.337708,0.487427,0.528409,0.06428,0.214213,0.538837,0.24725,0.212192,0.288022,0.307731,0.114507,36.014414,90.879425,0.227616,0.224501,0.313573,0.374451,0.137291,42.490024,113.632688,0.279291,0.258637,0.328647,0.382417,0.195274,91.230113,227.026498,0.393894,0.35302,0.497537,0.550698,0.232343,0.197457,0.257054,0.200533,0.132876,0.219594,0.219355,0.21698,0.239344,0.141411,0.888987,0.227171,0.153508,0.57545,0.114507,0.114507,0.301012,0.206241,0.090524,0.669304,1.464923,10.762807,0.219513,0.097796,0.745826,1.213149,0.452452,0.237407,0.159033,2.09244,0.4795,0.298951,0.349974],"diag_cls_stats":{"bicep_curls":{"mu":[-0.599493,0.39723,0.609964,-0.642745,0.367101,0.188462,0.219237,1.226417,-0.127047,0.021377,-0.348039,-0.293146,-0.039355,-0.103945,1.095034,1.287384,-0.417889,-1.07429,-0.17874,-0.00616,-0.019017,0.793857,1.09615,-0.629236,-0.868925,-0.484132,-0.060581,-0.026911,-0.273786,0.323139,-0.0039,-0.235485,-0.405653,-0.057739,-0.069795,0.568762,-0.300713,0.1811,-0.274738,0.569093,0.209589,0.421777,0.891501,-0.342472,0.253097,-0.315467,2.048814,-1.141894,-0.974709,0.933576,-0.362448,-0.633224,2.096123,-1.134388,-0.892669,0.060698,-1.039916,0.867915,0.296187,2.33449,0.484132,-0.484132,-0.417275,-1.284753,0.659197,0.023249,0.042011,-0.219656,1.426183,-0.398487,0.143675,2.333512,-0.432345,-0.896807,-1.063262,1.648433,0.367101,0.383601,0.268265],"sd":[0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.796108,0.782062,0.45,0.45,0.45,0.45,0.45,0.45,0.531161,0.45,0.549958,0.955033,0.45,0.45,1.440482,0.550241,0.772342,0.913503,0.45,0.45,0.485473,0.70028,0.922032,0.678842,0.612669,0.517359,0.45,0.45,1.024175,0.977043,0.700265,0.802581,0.45,0.45,0.45,0.45,0.590368,0.45,0.45,0.45,0.45,0.45,0.466524,0.453431,0.45,0.45,0.45,0.45,0.695202,0.45,1.913415,0.477504,1.39643,0.45,0.45,0.45,0.45,1.39547,0.45,0.45,0.45,0.545774,0.54998,0.45,1.092313,0.45,0.45,0.45,0.45,0.45,0.45,0.473326]},"dumbbell_rows":{"mu":[-0.087009,0.667188,-0.012914,-0.749161,0.4574,-0.272521,-0.284949,-0.806273,-0.404532,0.605408,-0.49252,-0.510262,-0.487126,-0.467202,-0.287197,-0.598214,0.737076,-0.274712,0.366168,-0.238025,-0.228102,-0.520847,0.281419,0.403795,-0.308661,0.690804,-0.207714,-0.197916,0.186712,-0.571437,0.500308,-0.797789,0.362519,-0.287436,-0.280348,-0.82418,0.651025,0.040848,-0.201528,-0.659959,-0.52089,-0.524925,-0.267057,-0.302323,0.609887,-0.44303,-0.129213,0.03432,0.090428,-0.101948,0.468168,-0.19019,-0.331928,0.059771,0.25002,-0.677539,-0.3239,-0.377181,0.479456,-0.302033,-0.690804,0.690804,0.138379,-0.552996,0.278412,-0.424962,-0.409829,-0.099152,-0.610214,-1.220268,-0.469956,-0.3246,-0.424571,0.733659,0.730195,-0.849879,0.4574,0.575134,-0.363991],"sd":[0.45,0.45,0.475426,0.461521,0.45,0.45,0.45,0.688026,0.782594,0.975575,0.823756,0.581824,0.45,0.45,0.613573,0.47811,0.611545,0.680346,1.140178,0.45,0.45,0.531267,0.835636,0.878743,0.641148,0.483783,0.45,0.45,0.946945,1.23177,0.93509,0.659323,1.221766,0.45,0.45,0.740527,0.997798,1.058158,0.773893,0.888984,0.45,0.45,0.614171,0.644304,0.839916,0.606709,0.678176,0.45,0.574607,0.543636,0.752482,0.45,0.61281,0.554963,0.773357,0.45,0.470233,0.45,0.45,0.45,0.483783,0.483783,0.45,0.636327,0.601865,0.45,0.45,0.45,0.45,0.637928,0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.508936,0.45]},"dumbbell_shoulder_press":{"mu":[-0.06723,0.865125,-0.44186,-0.802053,1.095925,-0.470274,-0.459134,0.155742,-0.023223,-0.131077,0.549384,-1.311283,-0.775649,-0.738111,-0.452137,0.226267,0.185832,0.328279,1.237553,-0.378807,-0.362565,0.3272,-0.046007,-0.318148,0.511221,1.135575,-0.431477,-0.435552,-0.2187,0.333673,-0.121811,0.49745,1.331131,-0.37492,-0.358737,0.133978,0.108609,-0.300969,0.653276,-1.601771,-0.77027,-0.823505,-0.879775,0.589972,0.266167,0.31435,0.542702,-0.157103,-0.369852,0.362532,0.13696,-0.413938,0.398007,-0.196928,-0.186239,0.19525,1.226192,-0.485038,0.395855,-0.229198,-1.135575,1.135575,0.167864,1.29683,-0.240052,-0.665606,-0.566725,-0.388598,-0.99663,-1.053194,-0.679792,-0.368849,-0.414356,-0.896299,-0.760761,-0.961237,1.095925,1.197682,-0.195713],"sd":[0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.499574,0.859842,0.75224,1.15075,0.45,0.45,0.45,0.684872,0.647709,0.573535,0.684851,1.167624,0.45,0.45,0.856287,0.823926,0.848598,0.886277,1.669768,0.45,0.45,1.135792,0.888021,1.012065,1.101835,0.995749,0.45,0.45,0.786355,0.91526,0.812111,1.235215,0.935884,0.45,0.45,0.539446,0.887873,0.643517,0.844168,0.760881,0.484983,0.489728,0.486703,0.614967,0.45,0.757119,0.690186,0.631886,0.553491,0.45,0.45,0.591264,0.815246,1.669768,1.669768,0.73046,0.462725,0.735005,0.45,0.45,0.45,0.45,0.876062,0.45,0.45,0.45,0.783607,1.238696,0.45,0.45,0.45,1.182402]},"jumping_jacks":{"mu":[2.718936,0.646026,-0.282591,-0.445611,0.277954,2.863935,2.844298,-0.949843,0.945475,-1.30227,-0.934098,-0.310109,2.582877,2.567257,-1.485783,1.006863,-0.938041,-1.107619,0.222642,2.688682,2.595533,-1.36624,0.403728,-0.285724,-0.332381,-0.05488,2.744558,2.696612,-0.958518,0.964918,-0.153026,-0.361115,0.195729,2.683121,2.665727,-1.044989,0.353398,-0.322205,-0.634955,-0.10543,2.726183,2.628662,-1.251278,1.244542,-1.107238,-1.346859,-1.145319,-1.799959,2.417861,-1.770301,-0.9867,2.213693,-0.947662,-1.451178,2.184099,2.286371,-0.773353,0.193428,0.398783,-0.26742,0.05488,-0.05488,-0.147086,-0.915106,1.072528,2.811978,2.906501,2.918806,-0.233581,0.361686,2.82086,-0.901956,0.897108,1.551186,-0.337503,-0.137093,0.277954,0.390747,-0.113759],"sd":[1.068813,0.45,0.473906,0.669113,0.571298,0.45,0.45,0.476792,0.539244,0.91712,0.494076,0.550252,1.106706,1.241553,0.45,0.50357,0.658199,0.621599,0.859591,1.30653,1.483141,0.631329,0.747238,1.159697,0.951301,0.466076,0.589524,0.609004,0.542568,0.672035,0.976323,0.792155,0.936157,1.189082,1.235822,0.689759,0.838939,1.155844,0.907044,0.722361,0.790664,0.848483,0.45,0.685019,0.698309,0.690644,0.45,0.470366,0.45,0.45,1.460147,0.945827,0.45,0.668599,0.846893,0.45,0.45,1.412508,0.822718,0.45,0.466076,0.466076,0.45,0.45,0.779603,0.683469,0.566224,0.49694,0.45,0.45,0.535432,0.45,1.036628,0.45,0.45,0.45,0.571298,0.45,0.45]},"lateral_shoulder_raises":{"mu":[-0.605002,-1.242729,-0.15243,1.636475,0.165481,0.192758,0.180037,1.022276,-0.852469,-0.270507,0.387236,0.030207,0.12139,0.07127,0.975352,-0.310883,-0.621384,0.706969,-0.739875,-0.200973,-0.186156,0.607055,-0.058462,-0.550394,0.293691,-0.547599,-0.118193,-0.098247,1.281052,-0.570351,-0.696674,0.27659,-0.32962,0.00571,0.020159,1.072191,-0.627489,-0.358597,0.376096,0.552854,0.162076,0.220179,1.104289,-0.421564,-0.620307,0.681338,-0.074619,0.590501,-0.38615,0.734565,-0.106789,-0.606187,-0.055862,0.867812,-0.735529,-1.010923,0.210501,0.507874,0.494336,-0.429274,0.547599,-0.547599,-0.093508,0.090126,0.633976,0.107813,-0.082193,-0.158035,1.077458,0.605083,0.104289,-0.224694,-0.385332,-0.390272,0.145345,0.177124,0.165481,0.211278,-0.129815],"sd":[0.45,0.45,0.47836,0.45,0.598709,0.45,0.45,0.509604,0.64219,0.944032,1.392862,0.573983,0.45,0.45,0.45,0.966235,0.641842,0.831196,0.45,0.45,0.45,0.767879,0.820025,0.868575,1.108477,0.45,0.45,0.45,0.659158,0.799501,0.894931,1.264251,0.507326,0.45,0.45,0.743709,0.815144,0.816391,1.14645,0.458198,0.45,0.45,0.45,0.777652,0.58791,0.911717,0.840258,0.686181,0.45,0.590825,0.925369,0.45,0.773776,0.782227,0.45,0.45,0.45,1.237042,0.45,0.45,0.45,0.45,0.45,0.612463,0.497578,0.45,0.45,0.45,0.517314,0.61923,0.45,0.45,0.45,0.73787,1.103094,0.45,0.598709,0.492272,0.45]},"lunges":{"mu":[0.031716,0.936887,-0.852854,-0.709667,0.684048,-0.509241,-0.516578,0.315377,0.010283,-0.174867,0.730044,-0.716506,-0.712823,-0.670718,-0.999565,0.905008,-0.09999,0.210025,0.35838,-0.444051,-0.434845,0.146496,-0.138672,-0.158317,0.289489,0.914006,-0.483705,-0.497977,0.628008,-0.016486,-0.491404,0.356035,-0.118885,-0.534546,-0.516971,-0.390764,0.550105,-0.366813,-0.082701,-0.452381,-0.713902,-0.76118,-0.993421,1.160023,-0.395163,-0.180718,0.207245,-0.102279,-0.108756,0.692639,-0.263178,-0.473269,0.310208,-0.240105,-0.066631,-0.382589,0.431849,-0.486013,0.574511,0.196914,-0.914006,0.914006,0.085129,0.350753,0.076536,-0.667029,-0.590625,-0.538221,-0.978497,-1.184112,-0.695164,-0.174813,-0.111654,-1.13511,-0.729439,-0.601677,0.684048,0.789597,-0.292858],"sd":[0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.502669,0.472364,0.982928,0.45,0.45,0.45,0.45,0.45,0.497916,0.7309,0.557759,0.45,0.45,0.509887,0.5573,0.709365,0.626926,0.76829,0.45,0.45,0.574112,0.559531,0.76908,0.728597,0.589124,0.45,0.45,0.45,0.770591,0.638555,0.989086,0.59873,0.45,0.45,0.4"#
    private static let defaultV9BundlePart3: String = #"5,0.45,0.552331,0.79956,0.612867,0.498708,0.45,0.697525,1.070215,0.45,0.722225,0.613461,0.455031,0.45,0.45,0.45,0.45,0.736569,0.76829,0.76829,0.494749,0.45,0.487799,0.45,0.45,0.45,0.45,0.610137,0.45,0.45,1.346319,0.45,0.994779,0.45,0.45,0.45,0.46957]},"pushups":{"mu":[-0.0722,0.842068,-0.941074,-0.277899,-1.265732,-0.760474,-0.770288,-1.25146,1.370704,0.725769,-0.010065,1.073564,-0.588347,-0.574388,-0.714666,-0.637035,1.512857,-0.368541,0.361163,-0.460682,-0.45827,-0.271384,-0.30744,1.087432,-0.241903,-0.549592,-0.548249,-0.57107,-0.577625,0.040991,1.094679,-0.398492,-0.433708,-0.449359,-0.44026,-0.425315,-0.178414,1.222029,-0.325841,0.627203,-0.452389,-0.430047,-0.841612,0.064172,1.429294,-0.378871,-0.463907,0.021424,0.402854,-1.267404,-0.12225,1.231368,-0.524209,0.316102,0.193863,0.292686,-1.59907,-0.449775,-1.742296,-0.284814,0.549592,-0.549592,-1.247875,-0.695027,-0.580154,-0.672532,-0.5743,-0.401172,-0.863267,0.744288,-0.490676,1.071182,1.126203,0.767884,0.463874,-0.771588,-1.265732,-1.245901,1.833974],"sd":[0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.50379,0.45,0.9514,0.483148,0.45,0.45,0.45,0.607088,0.577965,0.836185,0.815995,0.890344,0.45,0.45,0.679918,1.266129,0.949243,0.755367,0.45,0.45,0.45,0.512484,0.612842,0.918912,0.692646,0.45,0.45,0.45,0.839644,1.356521,1.173638,0.92011,0.45,0.45,0.45,0.49464,0.687547,0.875293,0.720109,0.537122,0.482743,0.601633,0.465493,0.887171,0.607474,0.673468,0.669325,0.734796,0.840723,0.614954,0.45,0.580335,0.45,0.45,0.45,0.45,0.524328,0.913835,0.45,0.45,0.45,0.45,0.45,0.45,0.706011,1.486327,0.45,0.45,0.45,0.45,0.45,0.547594]},"situps":{"mu":[-0.72287,-0.651061,1.498593,-0.195482,-1.141952,-0.414256,-0.401653,0.866545,-0.774147,0.275944,-0.112594,1.264413,0.347391,0.328447,0.998839,-0.260018,-0.531257,0.348939,-0.875541,-0.342719,-0.328047,0.355802,-0.405248,0.10662,-0.078166,-0.645366,-0.393461,-0.419622,-0.094451,-0.292379,0.239608,-0.205088,-0.699001,-0.396367,-0.410044,0.592261,0.037513,-0.173781,0.066851,0.869884,-0.115794,-0.154043,1.085361,-0.371693,-0.506823,0.38607,0.16655,0.429978,-0.480828,0.710647,-0.150196,-0.55808,-0.064617,0.220963,-0.141096,-0.308037,0.238518,0.444923,-1.171435,-0.26832,0.645366,-0.645366,0.810556,-0.022765,-0.585789,0.070799,-0.074177,-0.540154,1.240191,0.964756,-0.177844,-0.477393,-0.215014,-0.135531,0.035146,1.895243,-1.141952,-1.29796,-0.889585],"sd":[0.45,0.628602,0.727521,0.591188,0.45,0.45,0.45,0.667861,1.23085,0.926413,0.762516,0.45,0.45,0.45,0.45,1.118786,0.94791,0.805501,0.481387,0.45,0.45,0.794864,0.918459,0.815189,0.890343,0.66882,0.55733,0.53625,0.789275,0.88765,0.805102,0.832605,0.45,0.45,0.45,0.745758,0.553738,0.773178,0.755867,0.656707,0.45,0.45,0.45,1.002644,0.86911,0.74423,0.893099,0.701661,0.62778,0.45,0.489359,0.45,0.77103,0.741358,0.531178,0.46275,0.662327,0.671686,0.929868,0.64015,0.66882,0.66882,0.45,0.799017,1.095632,0.45,0.45,0.45,0.735879,0.572783,0.45,0.45,0.45,0.730399,0.935569,0.45,0.45,0.45,0.45]},"squats":{"mu":[-0.118583,-1.516096,-1.029444,1.838188,0.538174,-0.234643,-0.222057,-0.233646,-0.059123,0.115622,-0.075031,-0.441978,-0.443722,-0.406339,0.149252,-0.38383,0.107123,0.299063,-0.212398,-0.274325,-0.261636,-0.190815,-0.159483,0.313686,0.11025,0.009777,-0.189362,-0.154545,-0.462592,0.424852,-0.018911,0.422275,0.639542,-0.241587,-0.245941,0.215177,-0.150247,-0.069659,0.237452,-0.455376,-0.391908,-0.419238,0.28811,-0.508235,0.043124,0.533972,-0.452057,0.745233,-0.163853,-0.149918,0.354419,-0.077555,-0.063601,0.342514,-0.252221,0.249114,1.182441,-0.392275,0.5115,-0.179019,-0.009777,0.009777,1.011097,1.261474,-0.701483,-0.347132,-0.293424,-0.415624,-0.482956,0.303502,-0.359631,-0.341589,0.080238,0.08389,0.530111,-0.011483,0.538174,0.223072,-0.256353],"sd":[0.45,0.759177,0.462151,0.45,1.443543,0.45,0.45,0.63663,0.857424,1.059705,1.063535,1.258012,0.45,0.45,0.617709,0.515624,0.858926,0.969815,0.553603,0.45,0.45,0.806479,1.222046,0.956763,1.089966,1.07089,0.680336,0.743602,0.8867,1.032742,0.819886,0.913424,1.312906,0.45,0.45,0.752784,0.851065,0.888404,0.959714,0.86836,0.45,0.45,0.709074,0.59205,0.726505,1.102538,0.490295,0.691046,0.493856,0.606282,0.695372,0.5295,0.620791,0.717261,0.587403,0.45,0.491124,0.45,0.927462,0.45,1.07089,1.07089,2.165627,0.676801,0.575251,0.45,0.45,0.45,0.469171,0.52952,0.45,0.45,1.32001,0.822013,0.844007,0.45,1.443543,1.19824,1.561572]},"tricep_extensions":{"mu":[-0.434137,-0.940347,1.550722,0.383709,-0.993965,-0.432319,-0.436279,-0.182098,-0.128548,0.025359,0.304718,1.047045,0.064398,0.056347,0.761532,-1.031352,-0.080849,0.854573,-0.544771,-0.24964,-0.227385,0.179552,-0.543972,-0.115174,0.584946,-0.457448,-0.21308,-0.192551,0.53822,-0.579053,-0.462113,0.4782,-0.527041,-0.246585,-0.263222,0.16805,-0.471206,0.07483,0.180127,0.63879,-0.022108,-0.031541,0.900022,-1.052799,-0.07591,0.715914,-0.549423,1.229456,-0.447804,-0.038525,0.950476,-0.539953,-0.633546,1.08269,-0.400891,-0.670676,0.43646,0.258412,-0.040724,-0.384022,0.457448,-0.457448,-0.317916,0.408178,-0.448955,-0.136686,-0.256272,-0.07574,0.529602,0.786459,-0.084875,-0.469819,-0.179807,0.192501,0.830933,-0.305258,-0.993965,-1.029726,0.104345],"sd":[0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.535594,0.608241,0.860082,0.737504,0.45,0.45,0.45,0.45,0.491465,0.976792,0.882638,0.516149,0.45,0.45,0.754546,0.870908,0.657259,1.073326,0.45,0.45,0.45,0.831825,0.898976,0.762833,1.150438,0.45,0.45,0.45,0.880721,0.8577,0.651718,0.728816,0.45,0.45,0.45,0.45,0.483363,0.920328,0.853366,0.45,0.638424,0.544664,0.654022,0.867061,0.45,0.45,0.755548,0.596219,0.45,0.45,0.61263,0.45,0.45,0.45,0.45,0.45,0.555658,0.51322,0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.45,0.727418,0.520426,0.466919,0.45,0.45,0.45]}},"pca_mu":[1.018441,0.701655,0.392386,0.34275,0.354576,0.370462,0.994569,0.18478,-0.315311,-0.068057,-0.025448,0.569442,0.491184,1.302176,0.358212,-0.275352,-0.260473,-0.053599,0.075982,0.161048,0.403766,0.140456,-0.142194,-0.094441,-0.066653,0.124926,32.376011,82.754821,0.119991,-0.216945,-0.060835,0.063095,0.133417,32.920319,85.283536,0.01562,-0.124989,-0.093007,0.039599,0.741657,90.743184,240.471498,0.225326,-0.24653,-0.243686,0.024966,0.294771,0.440632,0.264597,0.398594,0.437491,0.163916,0.287604,0.460898,0.251498,0.503161,-0.480894,0.119066,0.632202,1.196471,0.875074,0.124926,0.933696,-0.093276,0.797751,0.661133,1.226816,9.94887,0.290345,0.836234,0.745361,1.81625,0.209449,0.321245,0.280774,3.819246,-0.290849,0.53405,1.16988],"pca_sd":[0.409756,0.288259,0.237448,0.311064,0.23975,0.424848,1.169134,0.228894,0.213144,0.316333,0.437311,0.26104,0.504223,1.424925,0.32268,0.337708,0.487427,0.528409,0.06428,0.214213,0.538837,0.24725,0.212192,0.288022,0.307731,0.114507,36.014414,90.879425,0.227616,0.224501,0.313573,0.374451,0.137291,42.490024,113.632688,0.279291,0.258637,0.328647,0.382417,0.195274,91.230113,227.026498,0.393894,0.35302,0.497537,0.550698,0.232343,0.197457,0.257054,0.200533,0.132876,0.219594,0.219355,0.21698,0.239344,0.141411,0.888987,0.227171,0.153508,0.57545,0.114507,0.114507,0.301012,0.206241,0.090524,0.669304,1.464923,10.762807,0.219513,0.097796,0.745826,1.213149,0.452452,0.237407,0.159033,2.09244,0.4795,0.298951,0.349974],"pca_proj":[[-0.196776,-0.05362,0.025092,0.03467,-0.020258,-0.199342,-0.198619,0.072105,-0.064164,0.081127,0.085473,0.024796,-0.183973,-0.184285,0.109447,-0.076514,0.051381,0.107382,-0.025138,-0.195382,-0.190551,0.100019,-0.037527,0.014232,0.046536,0.008138,-0.189579,-0.185206,0.077311,-0.070987,-0.006035,0.04496,-0.013945,-0.189931,-0.189624,0.083475,-0.029121,0.012492,0.06414,0.005033,-0.193901,-0.189386,0.09716,-0.091832,0.061154,0.120959,0.071499,0.144847,-0.175891,0.127839,0.07924,-0.164691,0.059577,0.123536,-0.166594,-0.160223,0.077196,-0.01558,-0.020243,0.009337,-0.008138,0.008138,0.018371,0.087054,-0.087342,-0.197768,-0.204405,-0.205613,0.020859,-0.016454,-0.199293,0.045043,-0.061168,-0.11904,0.025043,0.011022,-0.020258,-0.030366,-0.004436],[0.049888,0.160044,-0.196679,-0.101711,0.20608,-0.030658,-0.032743,-0.093966,0.046294,0.041413,0.015337,-0.237231,-0.132962,-0.12634,-0.208895,0.042605,0.131719,-0.039112,0.194759,-0.021349,-0.023731,-0.04319,-0.009829,0.056733,0.005092,0.193324,-0.022956,-0.024605,-0.034342,0.057386,0.025362,-0.009741,0.192627,-0.020762,-0.01922,-0.106655,0.060467,0.031356,0.004314,-0.248794,-0.108791,-0.118408,-0.230144,0.114674,0.108727,-0.064875,-0.005925,-0.064965,0.055259,-0.052887,0.025508,0.032861,0.003103,-0.065068,0.056144,0.056092,0.062887,-0.124876,0.105186,-0.02853,-0.193324,0.193324,0.037289,0.076867,-0.02055,-0.091611,-0.064435,-0.017574,-0.248763,-0.210168,-0.087131,-0.037963,-0.009608,-0.016082,-0.040875,-0.208945,0.20608,0.217105,0.001432],[-0.031638,-0.035497,0.054078,-0.022525,0.178866,0.077993,0.08172,0.221976,-0.130683,-0.098211,0.016525,-0.163821,0.029838,0.025821,0.104533,0.213521,-0.220224,-0.004316,-0.001853,0.035381,0.035368,0.119803,0.089517,-0.190601,-0.004521,0.053737,0.029706,0.030964,0.060825,0.031544,-0.129491,0.048855,0.059983,0.033957,0.033621,0.10037,0.011942,-0.165593,0.038046,-0.073683,0.025943,0.031969,0.08204,0.077909,-0.183616,0.026077,0.205105,-0.098847,-0.109458,0.207621,-0.060681,-0.152881,0.207916,-0.116074,-0.085323,-0.030664,0.092279,0.076832,0.198116,0.140771,-0.053737,0.053737,0.116036,0.014678,0.150262,0.047314,0.041211,0.010639,0.138474,-0.130892,0.029326,0.025552,-0.115748,-0.195144,-0.183664,0.125422,0.178866,0.180126,-0.17057],[0.053076,-0.138286,-0.003655,0.158014,0.002387,0.03621,0.034448,-0.049964,-0.004214,-0.164337,0.189753,0.001209,0.05599,0.05906,-0.015376,-0.119616,-0.119787,0.264144,-0.013814,0.048621,0.050718,-0.062391,-0.082493,-0.069702,0.211759,0.118755,0.081477,0.084262,0.130837,-0.046653,-0.18662,0.215381,0.051353,0.064084,0.064468,0.003862,-0.001319,-0.142911,0.163484,-0.105742,0.032248,0.015877,0.021164,-0.032776,-0.154107,0.203205,-0.190669,0.190488,0.026015,-0.044521,0.118362,-0.030964,-0.188265,0.199995,-0.008766,-0.015987,0.23839,-0.050621,0.053853,-0.176909,-0.118755,0.118755,0.050892,0.226946,-0.042427,0.052733,0.039291,0.05483,-0.044263,0.04891,0.045604,-0.255015,0.017691,-0.009223,0.107592,-0.101325,0.002387,0.000294,-0.06328],[-0.013182,-0.247036,0.00577,0.198421,0.186806,0.052274,0.055556,0.042328,-0.191234,0.150736,-0.152822,-0.146213,-0.001361,-0.001227,0.011002,-0.110162,0.108873,-0.082674,-0.102973,-0.00061,0.005718,0.012222,-0.094203,0.083388,-0.099511,-0.212388,-0.07721,-0.079816,-0.108704,0.074814,0.12098,-0.118711,0.186923,0.019449,0.020099,0.041667,-0.061263,0.045773,-0.076096,-0.006878,-0.014045,-0.020935,0.022328,-0.072924,0.063937,-0.058283,-0.100303,0.035579,0.063331,-0.012631,0.088369,-0.041938,-0.073189,-0.02011,0.085308,0.007189,0.125385,0.012765,0.162499,-0.098094,0.212388,-0.212388,0.331344,0.099542,-0.071842,0.028208,0.01849,-0.002848,-0.005102,0.135559,-0.018222,-0.118633,-0.097199,0.161122,0.114575,0.05459,0.186806,0.131816,-0.275409],[0.063745,0.011113,-0.188749,0.035374,-0.031429,-0.034103,-0.029204,-0.0202,0.160539,-0.078676,0.158943,0.028399,-0.011251,-0.004501,-0.081516,0.190471,-0.122495,0.079797,0.001894,-0.03701,-0.041524,0.012049,-0.014112,-0.038107,0.153849,-0.231653,-0.116899,-0.127669,-0.280361,0.318573,0.007422,0.173479,0.031973,-0.060042,-0.058872,-0.003434,0.052306,-0.080369,0.118936,0.11336,-0.022,-0.034485,-0.124769,0.239601,-0.126614,0.113597,0.004052,-0.01447,0.007453,-0.055493,-0.088501,0.104228,0.052025,-0.028976,-0.021411,0.186169,0.007029,-0.067864,-0.093371,-0.035395,0.231653,-0.231653,0.121534,0.086714,-0.129211,-0.021792,0.000104,-0.018008,-0.109948,0.084987,-0.04778,0.071181,0.163165,-0.172304,-0.204624,0.000338,-0.031429,-0.056123,-0.106284],[-0.050917,-0.087578,-0.08227,0.169292,0.063124,0.060669,0.063141,-0.03417,0.171077,0.007084,0.113227,-0.104873,-0.046481,-0.058442,0.015398,-0.006924,0.107275,0.025713,0.19045,0.092775,0.096603,0.145887,-0.132236,0.055899,0.000667,-0.033014,0.060319,0.064448,-0.02093,0.113695,-0.035246,0.137119,0.16647,0.150621,0.148299,0.253538,-0.421753,0.179681,0.092635,-0.097681,0.019365,0.038408,0.02793,-0.142699,0.179959,0.134999,0.064548,-0.008821,-0.051567,-0.114138,0.138265,0.020566,0.114215,0.059073,-0.158229,0.113955,-0.020223,0.126066,0.009185,0.187749,0.033014,-0.033014,-0.145315,0.012938,-0.058236,0.008253,0.014389,0.023126,0.080979,0.082674,0.052047,0.220991,0.004677,-0.018457,-0.007771,0.014661,0.063124,0.059446,0.216666],[0.011853,-0.035245,0.146604,-0.051538,-0.145989,-0.056683,-0.057326,0.03753,0.012982,0.061136,-0.119747,0.080316,0.052274,0.059123,-0.061545,0.096913,-0.032646,-0.044974,0.218341,0.038769,0.047094,0.207796,-0.404006,0.124178,-0.062469,0.107093,0.007672,-0.001485,0.047237,-0.004114,-0.035483,-0.012892,0.010117,-0.021937,-0.019578,0.218804,-0.227147,0.12172,-0.145594,-0.069911,-0.029664,-0.045873,-0.066355,0.22547,-0.074445,-0.112284,-0.003909,-0.037962,0.032694,0.100618,-0.229365,0.046905,0.033158,-0.083945,0.045713,0.025718,0.153822,0.133075,-0.225947,-0.165746,-0.107093,0.107093,0.12056,0.120427,-0.135003,0.01587,0.007733,-0.00359,0.022934,-0.00704,-0.021876,-0.191384,-0.136602,-0.046034,-0.09827,0.025019,-0.145989,-0.13349,-0.10664],[-0.020057,0.063278,0.23286,-0.18067,-0.130882,-0.037959,-0.025356,-0.072853,-0.025442,0.191241,0.019375,0.05709,0.039734,0.040434,0.072134,-0.028589,0.008628,0.069973,0.256319,0.140802,0.155942,-0.091166,0.14698,-0.012319,0.001147,-0.000156,-0.041158,-0.053458,-0.179033,0.052638,0.208948,0.027382,0.286912,0.135939,0.136388,-0.141225,0.255207,-0.067672,0.133721,-0.201628,-0.043371,-0.04061,0.086417,-0.105268,0.089945,0.135872,0.062793,0.017944,-0.07054,-0.058159,0.267324,-0.108648,0.02343,-0.030502,0.006179,0.056208,0.03027,0.15446,-0.191571,-0.003363,0.000156,-0.000156,0.083119,-0.014753,-0.077765,0.031466,0.020319,0.033168,0.080482,-0.09137,-0.007364,-0.033784,-0.149808,-0.054705,-0.098957,0.085022,-0.130882,-0.128838,-0.138911],[0.001993,0.134604,0.048323,-0.168847,0.006195,0.009694,0.014677,0.070248,-0.226147,0.069064,0.111165,-0.052117,0.002704,0.004078,-0.108384,0.037774,0.019309,0.053582,0.188538,0.032685,0.039591,0.25325,-0.185065,-0.161224,0.176614,-0.190665,-0.073122,-0.07836,0.09745,-0.189452,0.152066,-0.041748,0.018607,0.035265,0.044134,0.181204,-0.128756,-0.126061,0.143839,0.098722,0.021141,0.021808,-0.062531,0.057207,-0.001576,0.035897,-0.080211,-0.015461,0.084377,-0.015826,0.114308,-0.054716,-0.179075,0.06759,0.102844,-0.141096,-0.180545,-0.138017,0.027648,-0.094692,0.190665,-0.190665,-0.166192,-0.220853,0.197058,0.001063,-0.015114,0.041834,-0.03272,-0.130197,0.004343,-0.127605,-0.077006,-0.035242,-0.086959,-0.189121,0.006195,0.064938,0.014385],[-0.042859,0.041547,0.210755,-0.231693,0.078401,0.06873,0.054076,0.06689,-0.223423,0.175975,0.091743,-0.018899,0.039988,0.02974,-0.035035,0.122185,-0.00936,0.073602,-0.215669,-0.101119,-0.125099,-0.105496,-0.182781,0.367224,0.136935,0.08561,0.087579,0.095861,-0.041131,-0.035956,0.09383,0.177482,-0.147391,-0.093205,-0.105822,-0.08614,-0.059692,0.304134,0.252954,0.053425,0.057539,0.042942,-0.023331,0.091485,0.021061,0.120247,-0.001806,-0.015203,0.01331,-0.121265,0.143176,0.024103,0.007849,-0.014375,0.005839,0.128348,-0.032074,-0.095583,0.111219,0.070973,-0.08561,0.08561,0.053751,-0.108744,-0.087828,0.041531,0.05434,0.010569,0.09191,0.047173,0.04429,-0.021697,0.04201,-0.033386,-0.101582,0.163518,0.078401,0.057113,-0.04985],[0.03693,0.178065,0.240422,-0.2607,0.037277,-0.003999,0.010557,-0.208352,0.102664,-0.158906,0.16869,-0.013999,0.000148,0.004395,-0.100315,-0.029413,-0.032857,0.041301,-0.082186,-4.7e-05,0.01616,0.002711,-0.16878,-0.090954,-0.162904,-0.056042,-0.07174,-0.07429,0.02837,0.087931,-0.251587,3.3e-05,-0.089261,-0.005548,-0.00419,-0.132739,-0.177649,-0.096827,-0.379586,0.09562,0.00274,0.006011,-0.11766,0.016562,-0.11741,-0.029379,0.119612,0.012983,-0.118086,-0.092932,0.380419,-0.145327,0.042085,-0.008402,-0.030952,0.060529,0.011728,-0.061814,0.015431,0.110507,0.056042,-0.056042,0.034547,0.001862,-0.098097,0.003562,0.002743,0.004041,-0.069434,0.050095,-0.012966,0.015348,-0.16551,0.098421,0.132095,0.01845,0.037277,0.017169,-0.079353],[-0.014957,-0.127075,-0.149884,0.217015,0.001802,0.015941,0.019146,-0.193395,-0.001771,0.285704,-0.054683,-0.002282,-0.015326,-0.010598,0.002117,0.174182,-0.129117,0.108901,0.002547,0.064036,0.074975,-0.11545,0.034293,0.19232,-0.203773,-0.04895,-0.048337,-0.055195,0.205457,-0.039217,0.017511,0.08061,-0.080391,0.049701,0.054266,-0.158883,0.049025,0.136948,-0.210932,0.085224,-0.017592,-0.008555,0.011824,0.261676,-0.151988,0.096385,-0.025825,0.104763,-0.057132,-0.088531,0.161478,-0.016864,0.102714,0.034496,-0.125408,-0.113172,-0.066288,0.25417,0.153558,-0.185162,0.04895,-0.04895,-0.080467,-0.088713,0.097881,-0.003022,-0.01633,0.036204,0.045657,-0.125816,-0.009008,-0.038604,-0.055898,-0.13184,-0.131628,-0.226297,0.001802,-0.014713,0.066344],[0.056217,-0.145978,0.016944,0.171211,-0.082938,-0.033992,-0.025194,-0.031972,-0.145162,0.097252,-0.125289,0.059652,0.051166,0.066645,0.075974,-0.002256,-0.055344,-0.022765,0.067094,0.003327,0.021813,-0.066961,-0.062524,0.06408,0.050734,0.011886,-0.014669,-0.011789,-0.241368,0.26242,-0.041551,0.038171,-0.037072,-0.038287,-0.032054,-0.131946,-0.112219,0.121493,-0.043923,0.019095,0.052515,0.06378,0.034977,-0.14167,-0.050521,-0.010569,0.109947,-0.071376,-0.04455,0.029714,0.054356,-0.060026,0.031369,-0.039353,0.006926,-0.078737,0.148389,-0.50995,-0.066736,0.111452,-0.011886,0.011886,-0.100678,0.140224,0.376727,0.009251,-0.004548,0.008309,-0.107484,-0.112144,0.030423,-0.057792,-0.233996,-0.042431,-0.068516,-0.094244,-0.082938,-0.070373,0.143509],[-0.128777,-0.044579,0.043641,-0.096119,-0.026002,0.007377,-0.000781,-0.033368,-0.040336,0.026381,-0.085673,-0.00272,-0.062963,-0.070362,0.105081,0.012686,-0.164893,0.104406,0.108031,-0.005866,-0.022956,0.033807,-0.152174,0.107124,-0.128685,0.043397,0.055514,0.056063,-0.226311,0.108065,-0.105973,-0.266353,0.134708,0.012162,0.004397,0.067344,-0.064627,-0.107452,-0.027488,-0.120157,-0.053657,-0.074812,0.084948,0.034778,-0.14872,0.068642,0.153399,-0.029532,-0.115967,-0.104052,0.071836,0.051552,-0.056811,0.043623,0.01252,-0.076036,-0.119067,-0.083246,0.121508,-0.096093,-0.043397,0.043397,0.028161,-0.077905,0.172457,-0.02977,-0.022174,0.017539,0.102721,-0.022092,-0.028222,-0.056547,0.617636,0.065097,0.147083,-0.013858,-0.026002,-0.072964,-0.045011],[0.076053,0.013659,-0.008075,0.00418,0.002399,0.001691,0.015015,-0.179881,0.178587,-0.064226,0.020908,0.01426,0.048625,0.05008,0.091685,0.021094,-0.040471,0.004045,-0.066854,0.00563,0.022484,-0.022611,-0.069446,0.044012,-0.058511,-0.029472,-0.04445,-0.047252,0.17279,-0.537915,0.414292,0.137101,0.124258,0.033482,0.036617,0.01006,-0.056512,-0.027333,-0.026492,-0.07008,0.011341,0.017764,-0.010459,0.034107,-0.040214,-0.009529,0.214766,-0.112428,-0.107758,-0.032665,-0.018049,0.040751,0.105255,-0.02946,-0.069757,0.037505,0.093208,-0.277324,-0.012314,-0.028441,0.029472,-0.029472,0.137464,0.19348,0.175816,0.031029,0.029768,-0.027188,-0.100033,0.12234,0.005517,0.154142,0.134552,-0.011161,0.00295,0.032723,0.002399,-0.054141,-0.084451],[-0.035483,0.03958,0.161645,-0.142299,0.027965,0.034203,0.022451,-0.154137,0.31833,-0.181713,-0.154051,-0.02342,-0.026458,-0.035104,0.034096,-0.038083,-0.058377,-0.000225,-0.009192,-0.032763,-0.039441,-0.241529,-0.154367,0.143315,0.394311,-0.120739,0.03215,0.040395,-0.036612,0.002386,-0.060752,-0.213667,0.085824,-0.00652,-0.018476,-0.068278,-0.019364,0.114752,0.142339,0.01046,0.017299,0.01625,0.079742,-0.156026,-0.000691,-0.111208,0.133672,-0.006127,-0.116115,0.10463,-0.174538,0.010066,0.079772,0.058512,-0.126155,-0.058016,-0.005536,0.13891,0.205611,-0.244854,0.120739,-0.120739,-0.066643,0.011039,0.005192,-0.006189,0.001174,0.056355,0.021201,-0.115818,0.016841,-0.007701,-0.180691,-0.001199,-0.036475,-0.161502,0.027965,0.043831,-0.041765],[0.003484,-0.077217,0.138697,-0.015956,0.018927,0.014086,0.009682,-0.308728,-0.059856,0.177029,-0.266968,0.003824,-0.015508,-0.014923,-0.004245,-0.022597,-0.022225,-0.069572,-0.086123,-0.106163,-0.124633,0.205517,0.140566,-0.34267,0.093337,0.052914,0.054765,0.076702,-0.224519,-0.053284,0.194797,-0.009235,-0.144471,-0.088037,-0.092176,0.194061,-0.042948,-0.157523,0.041389,0.070545,0.053028,0.046055,0.009623,0.040683,-0.046537,-0.011758,0.028377,0.004808,-0.029343,-0.176673,0.111157,0.094077,0.15162,-0.043392,-0.09962,0.192297,0.157079,0.088104,0.177052,-0.025364,-0.052914,0.052914,-0.104519,0.10937,-0.184509,-0.015899,0.019784,0.032304,-0.020501,-0.075588,0.03108,-0.149286,0.00528,0.016858,-0.01001,-0.113476,0.018927,-0.04953,0.153618],[-0.02432,0.010244,0.022659,-0.049535,0.003176,-0.009836,-0.007804,-0.123817,0.167908,0.084945,0.094665,0.031324,0.024737,0.015637,0.020363,-0.099676,0.111934,-0.087284,-0.13905,0.016644,0.024338,0.339422,-0.196261,-0.127955,0.104351,0.043261,-0.004422,-0.000925,0.037068,0.193981,-0.025394,0.101475,-0.097675,-0.031184,-0.031774,-0.140731,0.187332,0.077849,0.117774,0.043305,-0.007344,-0.000174,-0.032953,0.024973,0.135363,-0.069149,0.004114,-0.151137,0.112378,-0.11785,0.120675,0.0346,-0.040091,-0.079109,0.10846,-0.288376,0.097538,0.285033,0.074804,-0.0581,-0.043261,0.043261,0.096118,0.205394,0.402785,0.014514,-0.014561,-0.030211,0.08097,0.076785,-0.007786,0.168459,0.075042,-0.008043,-0.020163,0.028668,0.003176,-0.029779,-0.053868],[0.014219,0.037551,-0.016154,-0.016653,-0.012619,-0.039175,-0.020989,0.089093,-0.115457,-0.011231,0.061654,0.031132,0.003721,0.01224,0.012231,-0.087336,0.033445,-0.158029,-0.079363,0.002302,0.02779,-0.356865,-0.089253,0.233839,0.0501,-0.017511,-0.060495,-0.072009,-0.027855,-0.03099,0.014543,-0.015672,-0.040841,0.064927,0.060482,0.225302,-0.057758,-0.306156,-0.074899,0.038982,0.023531,0.030856,0.004209,-0.024548,0.034927,-0.176657,0.007831,-0.008456,-0.000583,0.014085,0.187789,-0.126494,-0.094344,-0.174158,0.24435,-0.061707,0.221183,0.175111,0.07551,0.024799,0.017511,-0.017511,-0.224595,0.243869,-0.063748,-0.016477,-0.017048,-0.047658,-0.025069,-0.025103,0.018944,0.072637,0.196887,-0.156511,-0.278218,0.004668,-0.012619,0.007352,0.141665]],"pca_evals":[21.969123,10.417033,8.599947,6.79073,4.634987,2.748415,2.307089,2.009268,1.609178,1.50356,1.391799,1.149704,1.108958,1.0359,0.838709,0.812742,0.752658,0.745902,0.647456,0.615892],"pca_tail_var":0.35,"gate_weights":[12.600088,-3.151028,0.438613,-5.479744,-1.644419,-1.718883,2.835524,0.075491,-0.023289,-1.97789,6.812774],"gate_bias":-7.259468,"gate_threshold":0.6,"family_by_label":{"pushups":"horizontal_push","dumbbell_shoulder_press":"vertical_push","dumbbell_rows":"horizontal_pull","bicep_curls":"elbow_flexion_extension","tricep_extensions":"elbow_flexion_extension","lateral_shoulder_raises":"shoulder_isolation","squats":"lower_body_compound","lunges":"lower_body_compound","situps":"trunk_core","jumping_jacks":"cardio_plyo"}}"#

    static let defaultV9SubspaceOODModel: SubspaceOODModel? = {
        let jsonStr = defaultV9BundlePart0 + defaultV9BundlePart1 + defaultV9BundlePart2 + defaultV9BundlePart3
        guard let data = jsonStr.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SubspaceOODModel.self, from: data)
    }()

    static func scorePCASubspaceOOD(
        feats: [Double],
        model: SubspaceOODModel
    ) -> (difs: Double, dffs: Double, dmApprox: Double) {
        let d = model.pcaMu.count
        guard d > 0, feats.count >= d else { return (0.0, 0.0, 0.0) }
        let z = (0..<d).map { (feats[$0] - model.pcaMu[$0]) / max(1e-6, model.pcaSd[$0]) }
        let kModes = model.pcaProj.count
        var proj = [Double](); proj.reserveCapacity(kModes)
        var difsSq = 0.0
        for m in 0..<kModes {
            let row = model.pcaProj[m]
            var dot = 0.0
            for i in 0..<d { dot += row[i] * z[i] }
            proj.append(dot)
            difsSq += (dot * dot) / max(1e-6, model.pcaEvals[m])
        }
        let difs = (difsSq / Double(d)).squareRoot()
        var resSq = 0.0
        for i in 0..<d {
            var rec = 0.0
            for m in 0..<kModes { rec += model.pcaProj[m][i] * proj[m] }
            let diff = z[i] - rec
            resSq += diff * diff
        }
        let dffs = ((resSq / max(1e-6, model.pcaTailVar)) / Double(d)).squareRoot()
        return (difs, dffs, (difs * difs + dffs * dffs).squareRoot())
    }

    private static func validV9OODModel(_ m: SubspaceOODModel) -> Bool {
        // Fixed 79-D embedding and 11 gate inputs. Never score incomplete evidence.
        let d = 79
        func vector(_ v: [Double], count: Int = 79) -> Bool {
            v.count == count && v.allSatisfy { $0.isFinite }
        }
        guard [m.fisherMu, m.fisherSd, m.fisherFw, m.fisherWg,
               m.diagGMu, m.diagGSd, m.pcaMu, m.pcaSd].allSatisfy({ vector($0) }),
              [m.fisherSd, m.diagGSd, m.pcaSd].allSatisfy({ $0.allSatisfy { $0 >= 0.0 } }),
              !m.fisherCentroids.isEmpty,
              !m.pcaProj.isEmpty, m.pcaProj.count <= d,
              m.pcaProj.allSatisfy({ vector($0) }),
              vector(m.pcaEvals, count: m.pcaProj.count), m.pcaEvals.allSatisfy({ $0 > 0.0 }),
              m.pcaTailVar.isFinite, m.pcaTailVar > 0.0,
              vector(m.gateWeights, count: 11), m.gateBias.isFinite,
              m.gateThreshold.isFinite, (0.0...1.0).contains(m.gateThreshold) else { return false }
        for (label, cts) in m.fisherCentroids {
            guard !label.isEmpty, let family = m.familyByLabel[label], !family.isEmpty, family != "unknown",
                  !cts.isEmpty, cts.allSatisfy({ vector($0) }),
                  let st = m.diagClsStats[label], vector(st.mu), vector(st.sd),
                  st.sd.allSatisfy({ $0 >= 0.0 }) else { return false }
        }
        return true
    }

    static func scoreSubspaceOODGate(
        ax: [Double], ay: [Double], az: [Double],
        gxDPS: [Double]? = nil, gyDPS: [Double]? = nil, gzDPS: [Double]? = nil,
        model: SubspaceOODModel? = nil,
        sampleRateHz: Double = 50.0,
        famMinSim: Double = 0.25,
        exactMinMargin: Double = 0.015
    ) -> SubspaceOODDecision {
        let n = min(ax.count, min(ay.count, az.count))
        guard n >= 20, sampleRateHz.isFinite, sampleRateHz > 0.0 else {
            return SubspaceOODDecision(
                accepted: false, oodProb: 0.0, topExercise: nil, topFamily: nil,
                hierarchicalExercise: nil, cosSim: 0.0, margin: 0.0, diagMahal: 0.0,
                difs: 0.0, dffs: 0.0, rejectedReason: "insufficient_samples"
            )
        }
        let sf = extractStationaryHandFeatures(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz
        )
        guard sf.hasUsableMotion else {
            return SubspaceOODDecision(
                accepted: false, oodProb: 0.0, topExercise: nil, topFamily: nil,
                hierarchicalExercise: nil, cosSim: 0.0, margin: 0.0, diagMahal: 0.0,
                difs: 0.0, dffs: 0.0, rejectedReason: "unavailable_motion"
            )
        }
        guard sf.dynRMSG >= 0.06 else {
            return SubspaceOODDecision(
                accepted: false, oodProb: 0.0, topExercise: nil, topFamily: nil,
                hierarchicalExercise: nil, cosSim: 0.0, margin: 0.0, diagMahal: 0.0,
                difs: 0.0, dffs: 0.0, rejectedReason: "low_motion"
            )
        }
        guard let m = model ?? defaultV9SubspaceOODModel, validV9OODModel(m) else {
            return SubspaceOODDecision(
                accepted: false, oodProb: 0.0, topExercise: nil, topFamily: nil,
                hierarchicalExercise: nil, cosSim: 0.0, margin: 0.0, diagMahal: 0.0,
                difs: 0.0, dffs: 0.0, rejectedReason: "invalid_model"
            )
        }
        let f79 = embedBiomechHybrid79D(
            ax: ax, ay: ay, az: az, gxDPS: gxDPS, gyDPS: gyDPS, gzDPS: gzDPS, sampleRateHz: sampleRateHz
        )
        let d = m.fisherMu.count
        guard f79.count == d, f79.allSatisfy({ $0.isFinite }) else {
            return SubspaceOODDecision(
                accepted: false, oodProb: 0.0, topExercise: nil, topFamily: nil,
                hierarchicalExercise: nil, cosSim: 0.0, margin: 0.0, diagMahal: 0.0,
                difs: 0.0, dffs: 0.0, rejectedReason: "invalid_model"
            )
        }
        let e = l2Normalize((0..<d).map {
            ((f79[$0] - m.fisherMu[$0]) / max(1e-6, m.fisherSd[$0])) * m.fisherFw[$0] - m.fisherWg[$0]
        })
        let exScores = m.fisherCentroids.map { cls, cts -> (String, Double) in
            let s = cts.map { c in zip(e, c).reduce(0.0) { $0 + $1.0 * $1.1 } }.max() ?? 0.0
            return (cls, s)
        }.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0 < $1.0
        }
        let topEx = exScores[0].0
        let cos1 = exScores[0].1
        let margin = cos1 - (exScores.count > 1 ? exScores[1].1 : 0.0)

        // The model contract checked every centroid's diagonal statistics above.
        let clsSt = m.diagClsStats[topEx]!
        let zSq = (0..<d).map { i -> Double in
            let v = (((f79[i] - m.diagGMu[i]) / max(1e-6, m.diagGSd[i])) - clsSt.mu[i]) / max(1e-6, clsSt.sd[i])
            return v * v
        }
        let dd = Stats.mean(zSq).squareRoot()

        let sub = scorePCASubspaceOOD(feats: f79, model: m)
        let gateVec = [cos1, margin, dd, sub.difs, sub.dffs, sub.dmApprox, sf.dynRMSG, f79[30], f79[33], f79[36], sf.pcaLinearity1D]
        let logit = zip(m.gateWeights, gateVec).reduce(m.gateBias) { $0 + $1.0 * $1.1 }
        guard logit.isFinite, gateVec.allSatisfy({ $0.isFinite }) else {
            return SubspaceOODDecision(
                accepted: false, oodProb: 0.0, topExercise: nil, topFamily: nil,
                hierarchicalExercise: nil, cosSim: 0.0, margin: 0.0, diagMahal: 0.0,
                difs: 0.0, dffs: 0.0, rejectedReason: "invalid_model"
            )
        }
        let oodProb = 1.0 / (1.0 + exp(-max(-30.0, min(30.0, logit))))
        let accepted = oodProb >= m.gateThreshold

        var famScores: [String: Double] = [:]
        for (cls, sc) in exScores {
            let fm = m.familyByLabel[cls]!
            if famScores[fm] == nil || sc > famScores[fm]! { famScores[fm] = sc }
        }
        let ranked = famScores.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        let topFam = ranked[0]
        let tiedFamilies = ranked.count > 1 && ranked[1].value == topFam.value
        let famOut = (accepted && !tiedFamilies && topFam.value >= famMinSim) ? topFam.key : nil
        let inFam = exScores.filter { m.familyByLabel[$0.0] == topFam.key }
        let inFamMargin = inFam[0].1 - (inFam.count > 1 ? inFam[1].1 : 0.0)
        let hierEx = (famOut != nil && inFamMargin >= exactMinMargin) ? inFam[0].0 : nil

        return SubspaceOODDecision(
            accepted: accepted,
            oodProb: oodProb,
            topExercise: (accepted && (exScores.count == 1 || margin > 0.0)) ? topEx : nil,
            topFamily: famOut,
            hierarchicalExercise: hierEx,
            cosSim: cos1,
            margin: margin,
            diagMahal: dd,
            difs: sub.difs,
            dffs: sub.dffs,
            rejectedReason: accepted ? nil : "subspace_ood"
        )
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Canonical SHA-256 (Apple CryptoKit on Apple platforms, pure-Swift fallback elsewhere)

enum StravaDigest {
    static func sha256(_ data: Data) -> [UInt8] {
        #if canImport(CryptoKit)
        return Array(SHA256.hash(data: data))
        #else
        return pureSwiftSHA256(Array(data))
        #endif
    }

    static func sha256Hex(_ data: Data) -> String {
        sha256(data).map { String(format: "%02x", $0) }.joined()
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func u32Seed(fromCanonicalID id: String) -> UInt32 {
        let hash = sha256(Data(id.utf8))
        return UInt32(hash[0])
            | (UInt32(hash[1]) << 8)
            | (UInt32(hash[2]) << 16)
            | (UInt32(hash[3]) << 24)
    }

    #if !canImport(CryptoKit)
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private static func pureSwiftSHA256(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        ]
        var bytes = message
        let bitLen = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: bitLen >> UInt64(shift)))
        }
        @inline(__always) func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for offset in stride(from: 0, to: bytes.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let b = offset + i * 4
                w[i] = (UInt32(bytes[b]) << 24) | (UInt32(bytes[b + 1]) << 16)
                    | (UInt32(bytes[b + 2]) << 8) | UInt32(bytes[b + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for v in h {
            out.append(UInt8((v >> 24) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
        }
        return out
    }
    #endif
}

// MARK: - Sport Taxonomy & Format Mapping

enum StravaSportKind: String, Codable, Equatable, CaseIterable {
    case run
    case trailRun
    case indoorRun
    case walk
    case hike
    case ride
    case indoorRide
    case row
    case swim
    case strengthTraining
    case functionalFitness
    case hiit
    case elliptical
    case stairStepper
    case yoga
    case workout

    init(strapActivityKind raw: String, hasGPS: Bool) {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch normalized {
        case "run", "running", "outdoor_run", "gps_run":
            self = hasGPS ? .run : .indoorRun
        case "trail_run", "trail":
            self = .trailRun
        case "indoor_run", "treadmill":
            self = .indoorRun
        case "walk", "walking":
            self = .walk
        case "hike", "hiking", "rucking":
            self = .hike
        case "cycle", "cycling", "bike", "biking", "outdoor_cycling", "ride":
            self = hasGPS ? .ride : .indoorRide
        case "indoor_cycling", "spin", "virtual_ride":
            self = .indoorRide
        case "row", "rowing", "indoor_rowing":
            self = .row
        case "swim", "swimming", "lap_swimming":
            self = .swim
        case "strength", "strength_training", "weightlifting", "powerlifting", "calisthenics", "weights":
            self = .strengthTraining
        case "functional_fitness", "functional", "crossfit", "cross_training", "hyrox":
            self = .functionalFitness
        case "hiit", "mixed_hiit", "bootcamp", "box_jumps":
            self = .hiit
        case "elliptical":
            self = .elliptical
        case "stair_climber", "stair_stepper", "stairs":
            self = .stairStepper
        case "yoga", "pilates", "mobility", "stretching":
            self = .yoga
        default:
            self = .workout
        }
    }

    /// Official Strava v3 `sport_type` parameter values.
    var stravaSportType: String {
        switch self {
        case .run: return "Run"
        case .trailRun: return "TrailRun"
        case .indoorRun: return "Run"
        case .walk: return "Walk"
        case .hike: return "Hike"
        case .ride: return "Ride"
        case .indoorRide: return "VirtualRide"
        case .row: return "Rowing"
        case .swim: return "Swim"
        case .strengthTraining: return "WeightTraining"
        case .functionalFitness: return "Crossfit"
        case .hiit: return "HIIT"
        case .elliptical: return "Elliptical"
        case .stairStepper: return "StairStepper"
        case .yoga: return "Yoga"
        case .workout: return "Workout"
        }
    }

    /// Legacy Strava `activity_type` fallback for endpoints expecting v3 activity categories.
    var stravaLegacyActivityType: String {
        switch self {
        case .run, .trailRun, .indoorRun: return "run"
        case .walk: return "walk"
        case .hike: return "hike"
        case .ride, .indoorRide: return "ride"
        case .row: return "rowing"
        case .swim: return "swim"
        case .strengthTraining: return "weighttraining"
        case .functionalFitness: return "crossfit"
        case .elliptical: return "elliptical"
        case .stairStepper: return "stairstepper"
        case .yoga: return "yoga"
        case .hiit, .workout: return "workout"
        }
    }

    var tcxSport: String {
        switch self {
        case .run, .trailRun, .indoorRun: return "Running"
        case .ride, .indoorRide: return "Biking"
        default: return "Other"
        }
    }

    /// Garmin FIT (sport, sub_sport) constants matching FIT Profile 21.x.
    var fitSportTuple: (sport: UInt8, subSport: UInt8) {
        switch self {
        case .run: return (1, 0)              // running / generic
        case .trailRun: return (1, 3)         // running / trail
        case .indoorRun: return (1, 1)        // running / treadmill
        case .walk: return (11, 0)            // walking / generic
        case .hike: return (17, 0)            // hiking / generic
        case .ride: return (2, 0)             // cycling / generic
        case .indoorRide: return (2, 6)       // cycling / indoor_cycling
        case .row: return (15, 14)            // rowing / indoor_rowing
        case .swim: return (5, 17)            // swimming / lap_swimming
        case .strengthTraining: return (10, 20) // training / strength_training
        case .functionalFitness: return (10, 26) // training / cardio_training (CrossFit / Hybrid)
        case .hiit: return (10, 62)           // training / hiit
        case .elliptical: return (4, 15)      // fitness_equipment / elliptical
        case .stairStepper: return (4, 16)    // fitness_equipment / stair_climbing
        case .yoga: return (10, 43)           // training / yoga
        case .workout: return (10, 0)         // training / generic
        }
    }

    var isDistanceOriented: Bool {
        switch self {
        case .run, .trailRun, .indoorRun, .walk, .hike, .ride, .indoorRide, .row, .swim, .elliptical:
            return true
        case .strengthTraining, .functionalFitness, .hiit, .stairStepper, .yoga, .workout:
            return false
        }
    }
}

// MARK: - Canonical Workout Identity & Payload

enum StravaWorkoutSource: String, Codable, Equatable {
    case watchRun = "watch_run"
    case phoneGPSRun = "phone_gps_run"
    case phoneWorkout = "phone_workout"
    case mgBandSession = "mg_band_session"
}

enum StravaUploadFormat: String, Codable, Equatable {
    case fit
    case tcx
    case gpx

    var dataType: String { rawValue }
    var fileExtension: String { rawValue }
    var mimeType: String {
        switch self {
        case .fit: return "application/octet-stream"
        case .tcx: return "application/vnd.garmin.tcx+xml"
        case .gpx: return "application/gpx+xml"
        }
    }
}

struct StravaWorkoutSample: Codable, Equatable {
    let unix: Double
    var latitude: Double? = nil
    var longitude: Double? = nil
    var horizontalAccuracyMeters: Double? = nil
    var altitudeMeters: Double? = nil
    var verticalAccuracyMeters: Double? = nil
    var heartRateBPM: Int? = nil
    var cadence: Int? = nil
    var distanceMeters: Double? = nil
}

struct StravaWorkoutSegment: Codable, Equatable {
    let startUnix: Double
    let endUnix: Double
    let label: String
    var sport: StravaSportKind? = nil
    var distanceMeters: Double? = nil
    var avgHeartRateBPM: Int? = nil
    var maxHeartRateBPM: Int? = nil
    var repCount: Int? = nil
}

/// Unified, deduplicated representation of a completed Watch, iPhone, or MG Band workout.
struct StravaCanonicalWorkout: Codable, Equatable, Identifiable {
    let canonicalID: String
    let source: StravaWorkoutSource
    let sport: StravaSportKind
    let title: String
    let notes: String?
    let startedAtUnix: Double
    let endedAtUnix: Double
    let movingSeconds: Int
    let distanceMeters: Double
    let totalCalories: Double?
    let isIndoor: Bool
    let savedToHealthKit: Bool
    let samples: [StravaWorkoutSample]
    let segments: [StravaWorkoutSegment]
    let summaryAvgHeartRateBPM: Int?
    let summaryMaxHeartRateBPM: Int?
    let summaryHeartRateSampleCount: Int?

    var id: String { canonicalID }
    var externalID: String { "strap:\(canonicalID)" }
    var elapsedSeconds: Int { max(0, Int((endedAtUnix - startedAtUnix).rounded())) }

    static func canonicalRunID(for runID: UUID) -> String {
        "run-\(runID.uuidString.lowercased())"
    }

    static func canonicalSessionID(for sessionID: UUID) -> String {
        "session-\(sessionID.uuidString.lowercased())"
    }

    static func canonicalBandID(startUnix: Int, endUnix: Int) -> String {
        "band-\(startUnix)-\(endUnix)"
    }

    /// Strict anti-fabrication & completeness validation. Rejects incomplete,
    /// corrupt, or zero-telemetry sessions instead of synthesizing fake metrics.
    func validateForUpload() throws {
        guard startedAtUnix.isFinite, endedAtUnix.isFinite,
              startedAtUnix >= 1_600_000_000, endedAtUnix <= 2_500_000_000,
              endedAtUnix > startedAtUnix else {
            throw StravaUploadValidationError.invalidTimestamps
        }
        let duration = endedAtUnix - startedAtUnix
        guard duration >= 10, movingSeconds >= 0, Double(movingSeconds) <= duration + 2 else {
            throw StravaUploadValidationError.insufficientDuration
        }
        guard distanceMeters.isFinite, distanceMeters >= 0 else {
            throw StravaUploadValidationError.invalidDistance
        }
        if let kcal = totalCalories {
            guard kcal.isFinite, kcal >= 0, kcal <= 25_000 else {
                throw StravaUploadValidationError.invalidTelemetry("Invalid calories value")
            }
        }
        let validGPSPoints = samples.filter {
            guard let lat = $0.latitude, let lon = $0.longitude else { return false }
            return lat.isFinite && lon.isFinite && (-90...90).contains(lat) && (-180...180).contains(lon)
                && $0.unix.isFinite
        }
        let validHRPoints = samples.filter {
            guard let hr = $0.heartRateBPM else { return false }
            return (30...240).contains(hr) && $0.unix.isFinite
        }
        let hasQualifiedSummaryHR: Bool = {
            guard let avg = summaryAvgHeartRateBPM, (30...240).contains(avg),
                  let count = summaryHeartRateSampleCount, count >= 1 else { return false }
            return true
        }()
        if isIndoor {
            guard !validHRPoints.isEmpty || hasQualifiedSummaryHR || validGPSPoints.count >= 2 else {
                throw StravaUploadValidationError.noQualifiedTelemetry
            }
        } else {
            guard validGPSPoints.count >= 2 || !validHRPoints.isEmpty || hasQualifiedSummaryHR else {
                throw StravaUploadValidationError.noQualifiedTelemetry
            }
        }
        var lastUnix = -Double.infinity
        for s in samples {
            guard s.unix.isFinite, s.unix > lastUnix else {
                throw StravaUploadValidationError.nonMonotonicTimestamps
            }
            if let lat = s.latitude, let lon = s.longitude {
                guard lat.isFinite, (-90...90).contains(lat),
                      lon.isFinite, (-180...180).contains(lon) else {
                    throw StravaUploadValidationError.invalidTelemetry("Invalid coordinates")
                }
            }
            if let hr = s.heartRateBPM {
                guard (30...240).contains(hr) else {
                    throw StravaUploadValidationError.invalidTelemetry("Implausible heart rate")
                }
            }
            lastUnix = s.unix
        }
    }

    var formattedDescription: String {
        var lines: [String] = []
        if let notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(notes.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !segments.isEmpty {
            let setSummaries = segments.prefix(16).map { seg -> String in
                var parts = [seg.label]
                if let reps = seg.repCount, reps > 0 { parts.append("\(reps) reps") }
                if let dist = seg.distanceMeters, dist > 0 {
                    parts.append(String(format: "%.0fm", dist))
                }
                if let hr = seg.avgHeartRateBPM, (30...240).contains(hr) {
                    parts.append("\(hr) bpm")
                }
                return parts.joined(separator: " · ")
            }
            lines.append(setSummaries.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n\n")
    }
}

enum StravaUploadValidationError: LocalizedError, Equatable {
    case invalidTimestamps
    case insufficientDuration
    case invalidDistance
    case nonMonotonicTimestamps
    case noQualifiedTelemetry
    case invalidTelemetry(String)
    case payloadTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidTimestamps: return "Workout timestamps are outside FIT/Strava bounds."
        case .insufficientDuration: return "Completed workout duration must be at least 10 seconds."
        case .invalidDistance: return "Workout distance is invalid."
        case .nonMonotonicTimestamps: return "Workout sample timestamps must be strictly increasing."
        case .noQualifiedTelemetry: return "Workout has neither GPS track points nor qualified heart rate."
        case .invalidTelemetry(let msg): return msg
        case .payloadTooLarge: return "Encoded activity exceeds Strava's 25 MB limit."
        }
    }
}

// MARK: - Spec-Compliant Multi-Sport FIT + TCX Encoder

enum StravaActivityFileEncoder {
    static let maxUploadBytes = 25 * 1024 * 1024
    private static let fitEpochUnix = 631_065_600.0

    private struct FITField {
        let number: UInt8
        let size: UInt8
        let baseType: UInt8
    }

    static func crc16(_ data: Data) -> UInt16 {
        let table: [UInt16] = [
            0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
            0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400
        ]
        var crc: UInt16 = 0
        for byte in data {
            var tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc ^= tmp ^ table[Int(byte & 0xF)]
            tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc ^= tmp ^ table[Int((byte >> 4) & 0xF)]
        }
        return crc
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func writeDefinition(_ local: UInt8, global: UInt16, fields: [FITField], to data: inout Data) {
        data.append(0x40 | (local & 0x0F))
        data.append(0x00)
        data.append(0x00) // little endian
        appendLE(global, to: &data)
        data.append(UInt8(fields.count))
        for f in fields {
            data.append(f.number)
            data.append(f.size)
            data.append(f.baseType)
        }
    }

    private static func fitTimestamp(_ unix: Double) throws -> UInt32 {
        let seconds = (unix - fitEpochUnix).rounded()
        guard seconds.isFinite, seconds >= 0, seconds <= Double(UInt32.max - 1) else {
            throw StravaUploadValidationError.invalidTimestamps
        }
        return UInt32(seconds)
    }

    private static func coordinateSemicircles(_ degrees: Double) -> Int32 {
        let raw = (degrees * 2_147_483_648.0 / 180.0).rounded()
        if raw >= Double(Int32.max) { return Int32.min }
        return Int32(max(Double(Int32.min + 1), raw))
    }

    static func encodeFIT(_ workout: StravaCanonicalWorkout) throws -> Data {
        try workout.validateForUpload()

        let startFIT = try fitTimestamp(workout.startedAtUnix)
        let endFIT = try fitTimestamp(workout.endedAtUnix)
        let timerSeconds = workout.movingSeconds > 0 ? workout.movingSeconds : workout.elapsedSeconds
        let elapsedMS = UInt32(min(Double(UInt32.max - 1), max(0, (workout.endedAtUnix - workout.startedAtUnix) * 1000.0)))
        let timerMS = UInt32(min(Double(UInt32.max - 1), Double(timerSeconds) * 1000.0))

        let hasGPS = workout.samples.contains { $0.latitude != nil && $0.longitude != nil }
        let hasAltitude = workout.samples.contains { $0.altitudeMeters?.isFinite == true }
        let hasSampleHR = workout.samples.contains { $0.heartRateBPM != nil }
        let hasCadence = workout.samples.contains { $0.cadence != nil }
        let hasSampleDist = workout.samples.contains { $0.distanceMeters?.isFinite == true }

        let sampleHRValues = workout.samples.compactMap(\.heartRateBPM).filter { (30...240).contains($0) }
        let avgHR: UInt8 = {
            if !sampleHRValues.isEmpty {
                let mean = Double(sampleHRValues.reduce(0, +)) / Double(sampleHRValues.count)
                return UInt8(max(30, min(240, Int(mean.rounded()))))
            }
            if let summaryAvg = workout.summaryAvgHeartRateBPM, (30...240).contains(summaryAvg) {
                return UInt8(summaryAvg)
            }
            return 0xFF
        }()
        let maxHR: UInt8 = {
            if let m = sampleHRValues.max() { return UInt8(max(30, min(240, m))) }
            if let m = workout.summaryMaxHeartRateBPM, (30...240).contains(m) { return UInt8(m) }
            if avgHR != 0xFF { return avgHR }
            return 0xFF
        }()

        let distanceCM: UInt32 = {
            if workout.sport.isDistanceOriented || workout.distanceMeters > 0 {
                let cm = (workout.distanceMeters * 100.0).rounded()
                if cm.isFinite, cm >= 0, cm < Double(UInt32.max) {
                    return UInt32(cm)
                }
            }
            return UInt32.max
        }()

        let caloriesU16: UInt16 = {
            if let kcal = workout.totalCalories, kcal.isFinite, kcal > 0 {
                return UInt16(min(Double(UInt16.max - 1), kcal.rounded()))
            }
            return UInt16.max
        }()

        let sportTuple = workout.sport.fitSportTuple
        var body = Data()

        // 0: file_id (local 0, global 0)
        writeDefinition(0, global: 0, fields: [
            FITField(number: 0, size: 1, baseType: 0x00), // type (enum)
            FITField(number: 1, size: 2, baseType: 0x84), // manufacturer (uint16)
            FITField(number: 2, size: 2, baseType: 0x84), // product (uint16)
            FITField(number: 3, size: 4, baseType: 0x8C), // serial_number (uint32z)
            FITField(number: 4, size: 4, baseType: 0x86), // time_created (uint32)
        ], to: &body)
        body.append(0x00)
        body.append(4) // activity
        appendLE(UInt16(255), to: &body) // development
        appendLE(UInt16(1), to: &body)
        appendLE(max(1, StravaDigest.u32Seed(fromCanonicalID: workout.canonicalID)), to: &body)
        appendLE(startFIT, to: &body)

        // 1: event (local 1, global 21) -> timer start
        writeDefinition(1, global: 21, fields: [
            FITField(number: 253, size: 4, baseType: 0x86), // timestamp
            FITField(number: 0, size: 1, baseType: 0x00),   // event
            FITField(number: 1, size: 1, baseType: 0x00),   // event_type
        ], to: &body)
        body.append(0x01)
        appendLE(startFIT, to: &body)
        body.append(0) // timer
        body.append(0) // start

        // 2: record (local 2, global 20) — omit unrecorded channels cleanly
        var recordFields: [FITField] = [
            FITField(number: 253, size: 4, baseType: 0x86) // timestamp
        ]
        if hasGPS {
            recordFields.append(FITField(number: 0, size: 4, baseType: 0x85)) // position_lat
            recordFields.append(FITField(number: 1, size: 4, baseType: 0x85)) // position_long
        }
        if hasAltitude {
            recordFields.append(FITField(number: 2, size: 2, baseType: 0x84)) // altitude
        }
        if hasSampleHR || avgHR != 0xFF {
            recordFields.append(FITField(number: 3, size: 1, baseType: 0x02)) // heart_rate
        }
        if hasCadence {
            recordFields.append(FITField(number: 4, size: 1, baseType: 0x02)) // cadence
        }
        if hasSampleDist {
            recordFields.append(FITField(number: 5, size: 4, baseType: 0x86)) // distance (cm)
        }
        writeDefinition(2, global: 20, fields: recordFields, to: &body)

        let effectiveRecords: [StravaWorkoutSample]
        if !workout.samples.isEmpty {
            effectiveRecords = workout.samples
        } else {
            // Indoor / summary-HR workouts with no 1 Hz trace emit boundary anchor records
            // with measured session averages instead of fabricating artificial fluctuations.
            let summaryHRValue = avgHR == 0xFF ? nil : Int(avgHR)
            effectiveRecords = [
                StravaWorkoutSample(unix: workout.startedAtUnix, heartRateBPM: summaryHRValue, distanceMeters: 0),
                StravaWorkoutSample(unix: workout.endedAtUnix, heartRateBPM: summaryHRValue, distanceMeters: workout.distanceMeters)
            ]
        }

        var segIdx = 0
        var lastFIT = startFIT
        for sample in effectiveRecords {
            let ts = try fitTimestamp(sample.unix)
            if workout.segments.count > 1 {
                while segIdx + 1 < workout.segments.count,
                      sample.unix >= workout.segments[segIdx + 1].startUnix {
                    let pauseTS = try fitTimestamp(min(sample.unix, max(workout.startedAtUnix, workout.segments[segIdx].endUnix)))
                    let clampedPause = max(lastFIT, pauseTS)
                    body.append(0x01)
                    appendLE(clampedPause, to: &body)
                    body.append(0) // timer
                    body.append(4) // stop_all
                    let resumeTS = max(clampedPause, ts)
                    body.append(0x01)
                    appendLE(resumeTS, to: &body)
                    body.append(0) // timer
                    body.append(0) // start
                    lastFIT = resumeTS
                    segIdx += 1
                }
            }
            lastFIT = max(lastFIT, ts)
            body.append(0x02)
            appendLE(ts, to: &body)
            if hasGPS {
                if let lat = sample.latitude, let lon = sample.longitude {
                    appendLE(coordinateSemicircles(lat), to: &body)
                    appendLE(coordinateSemicircles(lon), to: &body)
                } else {
                    appendLE(Int32.max, to: &body)
                    appendLE(Int32.max, to: &body)
                }
            }
            if hasAltitude {
                if let alt = sample.altitudeMeters, alt.isFinite {
                    let encoded = UInt16(max(0, min(Double(UInt16.max - 1), ((alt + 500.0) * 5.0).rounded())))
                    appendLE(encoded, to: &body)
                } else {
                    appendLE(UInt16.max, to: &body)
                }
            }
            if hasSampleHR || avgHR != 0xFF {
                if let hr = sample.heartRateBPM, (30...240).contains(hr) {
                    body.append(UInt8(hr))
                } else if sampleHRValues.isEmpty && avgHR != 0xFF {
                    body.append(avgHR)
                } else {
                    body.append(0xFF)
                }
            }
            if hasCadence {
                if let cad = sample.cadence, (0...254).contains(cad) {
                    body.append(UInt8(cad))
                } else {
                    body.append(0xFF)
                }
            }
            if hasSampleDist {
                if let d = sample.distanceMeters, d.isFinite, d >= 0 {
                    appendLE(UInt32(min(Double(UInt32.max - 1), (d * 100.0).rounded())), to: &body)
                } else {
                    appendLE(UInt32.max, to: &body)
                }
            }
        }

        // Timer stop event
        body.append(0x01)
        appendLE(endFIT, to: &body)
        body.append(0) // timer
        body.append(4) // stop_all

        // 3: lap (local 3, global 19)
        writeDefinition(3, global: 19, fields: [
            FITField(number: 253, size: 4, baseType: 0x86), // timestamp
            FITField(number: 0, size: 1, baseType: 0x00),   // event
            FITField(number: 1, size: 1, baseType: 0x00),   // event_type
            FITField(number: 2, size: 4, baseType: 0x86),   // start_time
            FITField(number: 7, size: 4, baseType: 0x86),   // total_elapsed_time
            FITField(number: 8, size: 4, baseType: 0x86),   // total_timer_time
            FITField(number: 9, size: 4, baseType: 0x86),   // total_distance
            FITField(number: 15, size: 1, baseType: 0x02),  // avg_heart_rate
            FITField(number: 16, size: 1, baseType: 0x02),  // max_heart_rate
            FITField(number: 25, size: 1, baseType: 0x00),  // sport
            FITField(number: 39, size: 1, baseType: 0x00),  // sub_sport
        ], to: &body)

        let laps: [StravaWorkoutSegment] = workout.segments.isEmpty
            ? [StravaWorkoutSegment(
                startUnix: workout.startedAtUnix,
                endUnix: workout.endedAtUnix,
                label: workout.title,
                sport: workout.sport,
                distanceMeters: workout.distanceMeters > 0 ? workout.distanceMeters : nil,
                avgHeartRateBPM: avgHR == 0xFF ? nil : Int(avgHR),
                maxHeartRateBPM: maxHR == 0xFF ? nil : Int(maxHR),
                repCount: nil
            )]
            : workout.segments

        for seg in laps {
            let lapStart = try fitTimestamp(seg.startUnix)
            let lapEnd = try fitTimestamp(max(seg.startUnix, seg.endUnix))
            let lapDurMS = UInt32(min(Double(UInt32.max - 1), max(1000.0, (seg.endUnix - seg.startUnix) * 1000.0)))
            let lapDist: UInt32 = {
                if let d = seg.distanceMeters, d.isFinite, d >= 0 {
                    return UInt32(min(Double(UInt32.max - 1), (d * 100.0).rounded()))
                }
                return workout.segments.isEmpty ? distanceCM : UInt32.max
            }()
            let lapSport = (seg.sport ?? workout.sport).fitSportTuple
            body.append(0x03)
            appendLE(lapEnd, to: &body)
            body.append(9) // lap
            body.append(1) // stop
            appendLE(lapStart, to: &body)
            appendLE(lapDurMS, to: &body)
            appendLE(lapDurMS, to: &body)
            appendLE(lapDist, to: &body)
            body.append(seg.avgHeartRateBPM.flatMap { (30...240).contains($0) ? UInt8($0) : nil } ?? avgHR)
            body.append(seg.maxHeartRateBPM.flatMap { (30...240).contains($0) ? UInt8($0) : nil } ?? maxHR)
            body.append(lapSport.sport)
            body.append(lapSport.subSport)
        }

        // 4: session (local 4, global 18)
        writeDefinition(4, global: 18, fields: [
            FITField(number: 253, size: 4, baseType: 0x86), // timestamp
            FITField(number: 0, size: 1, baseType: 0x00),   // event
            FITField(number: 1, size: 1, baseType: 0x00),   // event_type
            FITField(number: 2, size: 4, baseType: 0x86),   // start_time
            FITField(number: 5, size: 1, baseType: 0x00),   // sport
            FITField(number: 6, size: 1, baseType: 0x00),   // sub_sport
            FITField(number: 7, size: 4, baseType: 0x86),   // total_elapsed_time
            FITField(number: 8, size: 4, baseType: 0x86),   // total_timer_time
            FITField(number: 9, size: 4, baseType: 0x86),   // total_distance
            FITField(number: 11, size: 2, baseType: 0x84),  // total_calories
            FITField(number: 16, size: 1, baseType: 0x02),  // avg_heart_rate
            FITField(number: 17, size: 1, baseType: 0x02),  // max_heart_rate
            FITField(number: 26, size: 2, baseType: 0x84),  // num_laps
        ], to: &body)
        body.append(0x04)
        appendLE(endFIT, to: &body)
        body.append(8) // session
        body.append(1) // stop
        appendLE(startFIT, to: &body)
        body.append(sportTuple.sport)
        body.append(sportTuple.subSport)
        appendLE(elapsedMS, to: &body)
        appendLE(timerMS, to: &body)
        appendLE(distanceCM, to: &body)
        appendLE(caloriesU16, to: &body)
        body.append(avgHR)
        body.append(maxHR)
        appendLE(UInt16(min(Int(UInt16.max), laps.count)), to: &body)

        // 5: activity (local 5, global 34)
        writeDefinition(5, global: 34, fields: [
            FITField(number: 253, size: 4, baseType: 0x86), // timestamp
            FITField(number: 0, size: 4, baseType: 0x86),   // total_timer_time
            FITField(number: 1, size: 2, baseType: 0x84),   // num_sessions
            FITField(number: 2, size: 1, baseType: 0x00),   // type (manual)
            FITField(number: 3, size: 1, baseType: 0x00),   // event
            FITField(number: 4, size: 1, baseType: 0x00),   // event_type
        ], to: &body)
        body.append(0x05)
        appendLE(endFIT, to: &body)
        appendLE(timerMS, to: &body)
        appendLE(UInt16(1), to: &body)
        body.append(0)
        body.append(26) // activity
        body.append(1)  // stop

        var header = Data()
        header.append(14)
        header.append(0x20)
        appendLE(UInt16(21171), to: &header)
        appendLE(UInt32(body.count), to: &header)
        header.append(contentsOf: Array(".FIT".utf8))
        appendLE(crc16(header), to: &header)

        var file = header + body
        appendLE(crc16(file), to: &file)
        guard file.count <= maxUploadBytes else {
            throw StravaUploadValidationError.payloadTooLarge
        }
        return file
    }

    static func encodeTCX(_ workout: StravaCanonicalWorkout) throws -> Data {
        try workout.validateForUpload()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let elapsed = max(1.0, workout.endedAtUnix - workout.startedAtUnix)
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<TrainingCenterDatabase xmlns=\"http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2\">\n"
        xml += "  <Activities>\n"
        xml += "    <Activity Sport=\"\(workout.sport.tcxSport)\">\n"
        xml += "      <Id>\(iso.string(from: Date(timeIntervalSince1970: workout.startedAtUnix)))</Id>\n"

        let segments: [StravaWorkoutSegment] = workout.segments.isEmpty
            ? [StravaWorkoutSegment(
                startUnix: workout.startedAtUnix,
                endUnix: workout.endedAtUnix,
                label: workout.title,
                sport: workout.sport,
                distanceMeters: workout.distanceMeters,
                avgHeartRateBPM: workout.summaryAvgHeartRateBPM,
                maxHeartRateBPM: workout.summaryMaxHeartRateBPM,
                repCount: nil
            )]
            : workout.segments

        for (index, seg) in segments.enumerated() {
            let lapSamples = workout.samples.filter { sample in
                if segments.count == 1 { return true }
                if index == segments.count - 1 {
                    return sample.unix >= seg.startUnix && sample.unix <= seg.endUnix
                }
                return sample.unix >= seg.startUnix && sample.unix < seg.endUnix
            }
            let lapDuration = max(1.0, seg.endUnix - seg.startUnix)
            xml += "      <Lap StartTime=\"\(iso.string(from: Date(timeIntervalSince1970: seg.startUnix)))\">\n"
            xml += String(format: "        <TotalTimeSeconds>%.1f</TotalTimeSeconds>\n", segments.count == 1 ? elapsed : lapDuration)
            xml += String(format: "        <DistanceMeters>%.1f</DistanceMeters>\n", max(0, seg.distanceMeters ?? (segments.count == 1 ? workout.distanceMeters : 0)))
            if segments.count == 1, let kcal = workout.totalCalories, kcal.isFinite, kcal > 0 {
                xml += "        <Calories>\(Int(kcal.rounded()))</Calories>\n"
            }
            if let avg = seg.avgHeartRateBPM ?? (segments.count == 1 ? workout.summaryAvgHeartRateBPM : nil),
               (30...240).contains(avg) {
                xml += "        <AverageHeartRateBpm><Value>\(avg)</Value></AverageHeartRateBpm>\n"
            }
            if let maxBpm = seg.maxHeartRateBPM ?? (segments.count == 1 ? workout.summaryMaxHeartRateBPM : nil),
               (30...240).contains(maxBpm) {
                xml += "        <MaximumHeartRateBpm><Value>\(maxBpm)</Value></MaximumHeartRateBpm>\n"
            }
            xml += "        <Intensity>Active</Intensity>\n"
            xml += "        <TriggerMethod>Manual</TriggerMethod>\n"
            let pts: [StravaWorkoutSample] = !lapSamples.isEmpty ? lapSamples : [
                StravaWorkoutSample(unix: seg.startUnix, heartRateBPM: seg.avgHeartRateBPM ?? workout.summaryAvgHeartRateBPM, distanceMeters: 0),
                StravaWorkoutSample(unix: seg.endUnix, heartRateBPM: seg.avgHeartRateBPM ?? workout.summaryAvgHeartRateBPM, distanceMeters: seg.distanceMeters)
            ]
            xml += "        <Track>\n"
            for pt in pts {
                xml += "          <Trackpoint>\n"
                xml += "            <Time>\(iso.string(from: Date(timeIntervalSince1970: pt.unix)))</Time>\n"
                if let lat = pt.latitude, let lon = pt.longitude {
                    xml += "            <Position><LatitudeDegrees>\(lat)</LatitudeDegrees><LongitudeDegrees>\(lon)</LongitudeDegrees></Position>\n"
                }
                if let alt = pt.altitudeMeters, alt.isFinite {
                    xml += String(format: "            <AltitudeMeters>%.1f</AltitudeMeters>\n", alt)
                }
                if let dist = pt.distanceMeters, dist.isFinite, dist >= 0 {
                    xml += String(format: "            <DistanceMeters>%.1f</DistanceMeters>\n", dist)
                }
                if let hr = pt.heartRateBPM, (30...240).contains(hr) {
                    xml += "            <HeartRateBpm><Value>\(hr)</Value></HeartRateBpm>\n"
                }
                if let cad = pt.cadence, (0...254).contains(cad) {
                    xml += "            <Cadence>\(cad)</Cadence>\n"
                }
                xml += "          </Trackpoint>\n"
            }
            xml += "        </Track>\n"
            xml += "      </Lap>\n"
        }

        let summaryNotes = workout.formattedDescription
        if !summaryNotes.isEmpty {
            xml += "      <Notes>\(escapeXML(summaryNotes))</Notes>\n"
        }
        xml += "    </Activity>\n"
        xml += "  </Activities>\n"
        xml += "</TrainingCenterDatabase>\n"

        guard let data = xml.data(using: .utf8), data.count <= maxUploadBytes else {
            throw StravaUploadValidationError.payloadTooLarge
        }
        return data
    }

    private static func escapeXML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

// MARK: - Official Strava OAuth & PKCE (Zero Embedded Client Secret)

struct StravaPKCE: Equatable {
    let codeVerifier: String
    let codeChallenge: String
    let state: String

    static func generate() -> StravaPKCE {
        let verifier = randomURLSafeToken(byteCount: 32)
        let challenge = StravaDigest.base64URL(Data(StravaDigest.sha256(Data(verifier.utf8))))
        let state = randomURLSafeToken(byteCount: 24)
        return StravaPKCE(codeVerifier: verifier, codeChallenge: challenge, state: state)
    }

    private static func randomURLSafeToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...255)
        }
        return StravaDigest.base64URL(Data(bytes))
    }
}

enum StravaOAuthError: LocalizedError, Equatable {
    case missingClientID
    case missingClientSecretOrBroker
    case insecureBrokerURL
    case stateMismatch
    case authorizationDenied(String)
    case missingAuthorizationCode
    case missingRequiredWriteScope
    case invalidCallbackURL
    case revokedOrExpiredToken
    case tokenExchangeFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingClientID: return "Enter your Strava API Client ID before connecting."
        case .missingClientSecretOrBroker: return "Strava API v3 requires either your personal Client Secret (stored in Keychain) or your own HTTPS token-exchange broker URL."
        case .insecureBrokerURL: return "Token-exchange broker URL must use HTTPS (localhost allowed for testing)."
        case .stateMismatch: return "OAuth callback state did not match this request."
        case .authorizationDenied(let reason): return "Strava authorization denied: \(reason)"
        case .missingAuthorizationCode: return "Strava OAuth callback did not return an authorization code."
        case .missingRequiredWriteScope: return "Strava authorization did not grant activity:write permission."
        case .invalidCallbackURL: return "Invalid Strava OAuth callback URL."
        case .revokedOrExpiredToken: return "Strava authorization expired or was revoked. Reconnect Strava."
        case .tokenExchangeFailed(let status, let msg): return "Strava OAuth error (HTTP \(status)): \(msg)"
        }
    }
}

struct StravaAuthorizationCallback: Equatable {
    let code: String
    let grantedScopes: [String]

    var hasActivityWriteScope: Bool {
        grantedScopes.contains("activity:write")
    }
}

enum StravaOAuthProtocol {
    static let authorizeEndpoint = URL(string: "https://www.strava.com/oauth/authorize")!
    static let tokenEndpoint = URL(string: "https://www.strava.com/oauth/token")!
    static let deauthorizeEndpoint = URL(string: "https://www.strava.com/oauth/deauthorize")!
    static let defaultRedirectScheme = "strap-strava"
    static let defaultRedirectURI = "strap-strava://localhost/oauth/callback"
    static let requiredScopes = "activity:write,activity:read_all"

    static func authorizationURL(
        clientId: String,
        redirectURI: String = defaultRedirectURI,
        scopes: String = requiredScopes,
        pkce: StravaPKCE,
        forceApprovalPrompt: Bool = false
    ) throws -> URL {
        let trimmedClient = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClient.isEmpty else { throw StravaOAuthError.missingClientID }
        var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClient),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "approval_prompt", value: forceApprovalPrompt ? "force" : "auto"),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let url = components.url else { throw StravaOAuthError.invalidCallbackURL }
        return url
    }

    static func parseCallback(url: URL, expectedState: String) throws -> StravaAuthorizationCallback {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw StravaOAuthError.invalidCallbackURL
        }
        let items = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, latest in latest }
        )
        if let err = items["error"], !err.isEmpty {
            throw StravaOAuthError.authorizationDenied(err)
        }
        guard items["state"] == expectedState else {
            throw StravaOAuthError.stateMismatch
        }
        guard let code = items["code"], !code.isEmpty else {
            throw StravaOAuthError.missingAuthorizationCode
        }
        let scopeRaw = items["scope"] ?? ""
        let scopes = scopeRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let callback = StravaAuthorizationCallback(code: code, grantedScopes: scopes)
        guard callback.hasActivityWriteScope else {
            throw StravaOAuthError.missingRequiredWriteScope
        }
        return callback
    }

    static func formEncodedBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let body = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    static func isDirectStravaHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "www.strava.com" || host == "strava.com" || host.hasSuffix(".strava.com")
    }

    static func validateTokenEndpoint(_ raw: String?) throws -> URL {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return tokenEndpoint }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw StravaOAuthError.insecureBrokerURL
        }
        let isLocal = host == "localhost" || host == "127.0.0.1"
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            throw StravaOAuthError.insecureBrokerURL
        }
        return url
    }

    static func tokenExchangeRequest(
        clientId: String,
        clientSecret: String?,
        code: String,
        codeVerifier: String? = nil,
        redirectURI: String? = nil,
        tokenURL: URL = tokenEndpoint
    ) throws -> URLRequest {
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isDirectStravaHost(tokenURL) && trimmedSecret.isEmpty {
            throw StravaOAuthError.missingClientSecretOrBroker
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var pairs: [(String, String)] = [
            ("client_id", clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("code", code),
            ("grant_type", "authorization_code"),
        ]
        if let verifier = codeVerifier, !verifier.isEmpty {
            pairs.append(("code_verifier", verifier))
        }
        if let redirectURI, !redirectURI.isEmpty {
            pairs.append(("redirect_uri", redirectURI))
        }
        if !trimmedSecret.isEmpty {
            pairs.append(("client_secret", trimmedSecret))
        }
        req.httpBody = formEncodedBody(pairs)
        return req
    }

    static func refreshRequest(
        clientId: String,
        clientSecret: String?,
        refreshToken: String,
        tokenURL: URL = tokenEndpoint
    ) throws -> URLRequest {
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isDirectStravaHost(tokenURL) && trimmedSecret.isEmpty {
            throw StravaOAuthError.missingClientSecretOrBroker
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var pairs: [(String, String)] = [
            ("client_id", clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        if !trimmedSecret.isEmpty {
            pairs.append(("client_secret", trimmedSecret))
        }
        req.httpBody = formEncodedBody(pairs)
        return req
    }

    static func deauthorizeRequest(
        accessToken: String,
        deauthorizeURL: URL = deauthorizeEndpoint
    ) -> URLRequest {
        var req = URLRequest(url: deauthorizeURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncodedBody([("access_token", accessToken)])
        return req
    }
}

// MARK: - Rate-Limit & Retry Policy

struct StravaRateLimitSnapshot: Codable, Equatable {
    var shortTermLimit: Int = 100
    var shortTermUsed: Int = 0
    var dailyLimit: Int = 1000
    var dailyUsed: Int = 0
    var blockedUntilUnix: TimeInterval = 0

    var isQuotaExhausted: Bool {
        shortTermUsed >= shortTermLimit || dailyUsed >= dailyLimit
    }

    mutating func update(from response: HTTPURLResponse, now: Date) {
        let headers = response.allHeaderFields
        func headerValue(_ name: String) -> String? {
            for (k, v) in headers {
                if String(describing: k).caseInsensitiveCompare(name) == .orderedSame {
                    return String(describing: v)
                }
            }
            return nil
        }

        if let limitRaw = headerValue("X-RateLimit-Limit") {
            let parts = limitRaw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                shortTermLimit = parts[0]
                dailyLimit = parts[1]
            }
        }
        if let usageRaw = headerValue("X-RateLimit-Usage") {
            let parts = usageRaw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2, parts[0] >= 0, parts[1] >= 0 {
                shortTermUsed = parts[0]
                dailyUsed = parts[1]
            }
        }

        if response.statusCode == 429 || isQuotaExhausted {
            var retryDelay: TimeInterval = 900 // default 15-min Strava short window
            if let retryRaw = headerValue("Retry-After"),
               let seconds = TimeInterval(retryRaw.trimmingCharacters(in: .whitespaces)),
               seconds.isFinite, seconds > 0 {
                retryDelay = min(86_400, max(5, seconds))
            }
            blockedUntilUnix = max(blockedUntilUnix, now.timeIntervalSince1970 + retryDelay)
        }
    }
}

enum StravaRetryPolicy {
    static let baseDelaySeconds: TimeInterval = 30
    static let maxDelaySeconds: TimeInterval = 3_600

    static func backoffSeconds(attempt: Int, retryAfterSeconds: TimeInterval? = nil) -> TimeInterval {
        let exp = min(maxDelaySeconds, baseDelaySeconds * pow(2.0, Double(max(0, min(attempt, 7)))))
        if let retryAfterSeconds, retryAfterSeconds.isFinite, retryAfterSeconds > 0 {
            return min(86_400, max(exp, retryAfterSeconds))
        }
        return exp
    }
}

// MARK: - Canonical Receipt & Duplicate Overlap Prevention

struct StravaUploadedReceipt: Codable, Equatable {
    let canonicalID: String
    let externalID: String
    let activityID: Int?
    let uploadID: Int?
    let source: StravaWorkoutSource
    let sport: StravaSportKind
    let startedAtUnix: Double
    let endedAtUnix: Double
    let distanceMeters: Double
    let uploadedAtUnix: Double
    var revision: Int? = nil
    var athleteID: Int? = nil

    init(
        canonicalID: String,
        externalID: String,
        activityID: Int?,
        uploadID: Int?,
        source: StravaWorkoutSource,
        sport: StravaSportKind,
        startedAtUnix: Double,
        endedAtUnix: Double,
        distanceMeters: Double,
        uploadedAtUnix: Double,
        revision: Int? = nil,
        athleteID: Int? = nil
    ) {
        self.canonicalID = canonicalID
        self.externalID = externalID
        self.activityID = activityID
        self.uploadID = uploadID
        self.source = source
        self.sport = sport
        self.startedAtUnix = startedAtUnix
        self.endedAtUnix = endedAtUnix
        self.distanceMeters = distanceMeters
        self.uploadedAtUnix = uploadedAtUnix
        self.revision = revision
        self.athleteID = athleteID
    }

    /// Prevents duplicate Strava entries across Watch, iPhone, MG Band, and HealthKit
    /// even if uploaded via another route or slightly trimmed at pause boundaries.
    func overlapsWindow(startUnix: Double, endUnix: Double) -> Bool {
        let startA = min(startedAtUnix, endedAtUnix)
        let endA = max(startedAtUnix, endedAtUnix)
        let startB = min(startUnix, endUnix)
        let endB = max(startUnix, endUnix)
        let intersection = min(endA, endB) - max(startA, startB)
        guard intersection > 0 else { return false }
        let minDuration = max(1.0, min(endA - startA, endB - startB))
        if intersection / minDuration >= 0.50 { return true }
        let maxDuration = max(1.0, max(endA - startA, endB - startB))
        return abs(startA - startB) <= 120 && abs((endA - startA) - (endB - startB)) / maxDuration <= 0.15
    }
}

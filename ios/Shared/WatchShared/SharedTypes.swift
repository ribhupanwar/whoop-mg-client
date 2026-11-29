import Foundation
import CoreLocation

// MARK: - Shared Workout Types

/// Workout phase shared between iOS and watchOS
enum WorkoutPhase: String, Codable, Equatable, CaseIterable {
    case idle
    case preparing
    case recording
    case paused
    case saving
    case saved
    case discarded
}

/// Activity kind shared between platforms
enum ActivityKind: String, Codable, CaseIterable, Identifiable {
    case run
    case outdoorRun
    case trailRun
    case intervalRun
    case walk
    case hiking
    case cycling
    case mountainBiking
    case swimming
    case other
    
    var id: String { rawValue }
    
    var label: String {
        switch self {
        case .run: return "Run"
        case .outdoorRun: return "Outdoor Running"
        case .trailRun: return "Trail Running"
        case .intervalRun: return "Interval Running"
        case .walk: return "Walk"
        case .hiking: return "Hiking"
        case .cycling: return "Cycling"
        case .mountainBiking: return "Mountain Biking"
        case .swimming: return "Swimming"
        case .other: return "Other"
        }
    }
    
    var supportsGPS: Bool {
        switch self {
        case .run, .outdoorRun, .trailRun, .intervalRun,
             .walk, .hiking, .cycling, .mountainBiking,
             .swimming:
            return true
        default:
            return false
        }
    }

    var icon: String {
        switch self {
        case .run, .outdoorRun, .trailRun, .intervalRun:
            return "figure.run"
        case .walk:
            return "figure.walk"
        case .hiking:
            return "figure.hiking"
        case .cycling, .mountainBiking:
            return "figure.outdoor.cycle"
        case .swimming:
            return "figure.pool.swim"
        case .other:
            return "figure.mixed.cardio"
        }
    }
}

/// Workout metrics shared between platforms
struct WorkoutMetrics: Codable, Equatable {
    var elapsedSeconds: Int = 0
    var distanceMeters: Double = 0
    var currentPace: String? = nil
    var averagePace: String? = nil
    var averageHeartRate: Int?
    var maximumHeartRate: Int?
    var currentHR: Int? = nil
    var calories: Int?
    var activityStrain: Double?
    var cadence: Int? = nil
    var gpsAccuracy: Double? = nil
    var hasGPS: Bool = false
    var isPaused: Bool = false
    var batteryPercent: Int? = nil
    var bandConnected: Bool = false
    var bandBattery: Int? = nil
    var splits: [WorkoutSplit] = []
}

/// Single split data
struct WorkoutSplit: Codable, Equatable, Identifiable {
    let id = UUID()
    let index: Int
    let distanceMeters: Double
    let elapsedSeconds: Int
    let averageHeartRate: Int?
    
    var paceString: String {
        let pace = Double(elapsedSeconds) / (distanceMeters / 1000)
        return String(format: "%d:%02d /km", Int(pace) / 60, Int(pace) % 60)
    }
}

/// Route point with optional HR
struct WorkoutRoutePoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let unix: TimeInterval
    let accuracyMeters: Double
    let heartRate: Int?
    
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
    
    var clLocation: CLLocation {
        CLLocation(
            coordinate: coordinate,
            altitude: 0,
            horizontalAccuracy: accuracyMeters,
            verticalAccuracy: -1,
            timestamp: Date(timeIntervalSince1970: unix)
        )
    }
}

/// Complete workout session
struct WorkoutSession: Codable, Identifiable, Equatable {
    let id: UUID
    let activityKind: String
    let activityLabel: String
    let startedAt: Date
    var endedAt: Date?
    var phase: WorkoutPhase = .idle
    var metrics: WorkoutMetrics = WorkoutMetrics()
    var route: [WorkoutRoutePoint] = []
    var hasGPS: Bool = false
    var exportHeartRate: [WorkoutExportHeartRate]? = nil
    var exportPauses: [WorkoutExportPause]? = nil
    
    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }
    
    var isComplete: Bool {
        phase == .saved || phase == .discarded
    }
}

/// Heart rate export sample
struct WorkoutExportHeartRate: Codable, Equatable {
    let unix: TimeInterval
    let bpm: Int
}

/// Pause period export
struct WorkoutExportPause: Codable, Equatable {
    let start: Date
    let end: Date
}

// MARK: - GPS Run Types (for export compatibility)

struct GPSRunPoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let unix: TimeInterval
    let accuracyMeters: Double
}

struct GPSRunRecord: Codable, Identifiable, Equatable {
    var id: UUID
    let startedAt: Date
    let endedAt: Date
    let movingSeconds: Int
    let distanceMeters: Double
    let splitSeconds: [Int]
    let route: [GPSRunPoint]
    
    var paceSecondsPerKM: Double? {
        guard distanceMeters >= 100, movingSeconds > 0 else { return nil }
        return Double(movingSeconds) / (distanceMeters / 1000)
    }
}

// MARK: - Band/Biometric Types

/// Heart rate sample with timestamp
struct HeartRateSample: Codable, Equatable, Identifiable {
    let id = UUID()
    let time: Date
    let bpm: Int
}

/// Native sensor snapshot (from WHOOP band)
struct NativeSensorSnapshot: Codable, Equatable {
    static let unavailablePSNR = -128
    static let validCadenceRange = 0...250
    
    let observedAt: Date
    let sampleObservedAt: Date?
    let contactObservedAt: Date?
    let sampleWearing: Bool?
    let source: String
    let wristContact: WristContactState
    let wristStateRaw: UInt16?
    let psnrA: Int?
    let psnrB: Int?
    let signalQualityLogVariance: Double?
    let hrQualityFlags: Int?
    let stepCadenceSPM: Int?
    let activityClass: Int?
    let skinTempC: Double?
    let spo2CandidateRaw: Int?
    let spo2CandidateKind: Spo2CandidateKind
    
    var capacitiveTouch: Bool? {
        wristStateRaw.map { ($0 & 0x0001) != 0 }
    }
    
    var opticalReflectance: Bool? {
        wristStateRaw.map { ($0 & 0x0002) != 0 }
    }
    
    var onBodyPlacement: Bool? {
        wristStateRaw.map { ($0 & 0x0004) != 0 }
    }
    
    func isFresh(at now: Date = Date(), maxAge: TimeInterval = 600) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= 0 && age <= maxAge
    }
    
    func recentStepCadence(at now: Date, connected: Bool, maxAge: TimeInterval = 15) -> Int? {
        guard connected, sampleWearing == true, wristContact != .offWrist,
              wristContact != .uncertain,
              let sampleDate = sampleObservedAt,
              now.timeIntervalSince(sampleDate) >= 0 && now.timeIntervalSince(sampleDate) <= maxAge else { return nil }
        return stepCadenceSPM
    }
}

enum WristContactState: String, Codable, Equatable {
    case unknown
    case onWrist
    case offWrist
    case uncertain
}

enum Spo2CandidateKind: String, Codable, Equatable {
    case absent
    case candidate
    case validated
}

// MARK: - User Profile

enum Sex: String, Codable, CaseIterable, Equatable {
    case male
    case female
    case unspecified
}

enum HKBiologicalSex: String, Codable, CaseIterable, Equatable {
    case male
    case female
    case unspecified
}

enum ActivityPickerCategory: String, CaseIterable, Identifiable {
    case all = "ALL"
    case strain = "STRAIN"
    case recovery = "RECOVERY"
    case sleep = "SLEEP"

    var id: String { rawValue }

    private static let recoveryLabels: Set<String> = [
        "acupuncture", "air compression", "air compression (normatec)",
        "breathwork", "bright light therapy", "chiropractor", "cold shower",
        "contrast therapy", "ice bath", "massage", "meditation", "sauna",
        "stretching", "yoga", "breathing", "relaxation", "recovery"
    ]

    func includes(_ activity: ActivityKind) -> Bool {
        let name = activity.label.lowercased()
        switch self {
        case .all: return true
        case .sleep:
            return name == "sleep" || name == "nap"
        case .recovery:
            return Self.recoveryLabels.contains(name)
        case .strain:
            return !Self.sleep.includes(activity) && !Self.recovery.includes(activity)
        }
    }
}

// MARK: - Recovery/HRV

struct HRZone: Codable, Equatable {
    let index: Int
    let label: String
    let minHR: Int
    let maxHR: Int
    let color: String // Hex color string
}

struct HrvResult: Codable, Equatable {
    let hrv: Double
    let sampleCount: Int
    let quality: Double
}

// MARK: - Day Metrics

struct DayMetrics: Codable, Equatable {
    let dateKey: String
    var strain: Double?
    var restingHR: Double?
    var hrv: Double?
    var sleepDurationReliable: Bool?
    var restingHRWindowSeconds: Int?
    var state: String?
}

// MARK: - Journal

struct JournalEntry: Codable, Equatable, Identifiable {
    let id: UUID
    let dateKey: String
    var responses: [String: String]
    let createdAt: Date
    var updatedAt: Date
}

// MARK: - Settings

struct AppSettings: Codable, Equatable {
    var weightKG: Double?
    var heightCM: Double?
    var sex: Sex = .unspecified
    var age: Int?
    var ageConfirmed: Bool = false
    var birthDate: ProfileBirthDate?
    var maxHROverride: Int?
    var restingHROverride: Double?
    var sleepNeedHours: Double = 8
    var sleepIntent: SleepIntent = .standard
    var healthKitEnabled: Bool = false
    var dashboardOrder: [DashboardRow] = DashboardRow.allCases
    var hiddenDashboardRows: [DashboardRow] = []
    var designPreview: Bool = false
    
    func profileMaxHeartRate() -> Double? {
        maxHROverride.map(Double.init) ?? (age.map { 208.0 - 0.7 * Double($0) })
    }
    
    func profileAge() -> Int? {
        ageConfirmed ? age : (birthDate?.age)
    }
}

struct ProfileBirthDate: Codable, Equatable {
    let year: Int
    let month: Int
    let day: Int
    
    var age: Int {
        let cal = Calendar.current
        let now = Date()
        let birth = cal.date(from: DateComponents(year: year, month: month, day: day)) ?? now
        return cal.dateComponents([.year], from: birth, to: now).year ?? 0
    }
}

enum SleepIntent: String, Codable, CaseIterable, Equatable {
    case standard
    case peak
    case recovery
}

enum DashboardRow: String, Codable, CaseIterable, Identifiable {
    case recovery, strain, sleep, hrv, stress, steps, activity, healthspan, fitness, journal
    var id: String { rawValue }
}

// MARK: - Workout History

final class WorkoutHistory {
    private let fileURL: URL
    private let defaults: UserDefaults
    private let key = "strap.workouts.v1"
    
    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let suffix: String
        if directory == nil && defaults !== UserDefaults.standard {
            let idKey = "strap.workout.test.storageID"
            let id = defaults.string(forKey: idKey) ?? UUID().uuidString
            defaults.set(id, forKey: idKey)
            suffix = "workouts-\(id).json"
        } else {
            suffix = "workouts-v1.json"
        }
        self.fileURL = root.appendingPathComponent("Strap", isDirectory: true)
            .appendingPathComponent(suffix)
    }
    
    func all() -> [WorkoutSession] {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            guard let data = try? Data(contentsOf: fileURL),
                  let sessions = try? JSONDecoder().decode([WorkoutSession].self, from: data) else {
                return []
            }
            return sessions.sorted { $0.startedAt > $1.startedAt }
        }
        guard let legacy = defaults.data(forKey: key),
              let sessions = try? JSONDecoder().decode([WorkoutSession].self, from: legacy) else { return [] }
        if persist(sessions) { defaults.removeObject(forKey: key) }
        return sessions.sorted { $0.startedAt > $1.startedAt }
    }
    
    @discardableResult
    private func persist(_ sessions: [WorkoutSession]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(sessions)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            return true
        } catch {
            return false
        }
    }
    
    private var currentArchiveReadable: Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return true }
        guard let data = try? Data(contentsOf: fileURL) else { return false }
        return (try? JSONDecoder().decode([WorkoutSession].self, from: data)) != nil
    }
    
    @discardableResult
    func save(_ session: WorkoutSession) -> Bool {
        guard currentArchiveReadable else { return false }
        var sessions = all()
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        return persist(sessions)
    }
    
    @discardableResult
    func delete(id: UUID) -> Bool {
        guard currentArchiveReadable else { return false }
        return persist(all().filter { $0.id != id })
    }
}

// MARK: - GPS Run History (Legacy)

final class GPSRunHistory {
    private let defaults: UserDefaults
    private let key = "strap.gps.runs.v1"
    private let fileURL: URL
    
    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let suffix: String
        if directory == nil && defaults !== UserDefaults.standard {
            let idKey = "strap.gps.test.storageID"
            let id = defaults.string(forKey: idKey) ?? UUID().uuidString
            defaults.set(id, forKey: idKey)
            suffix = "gps-runs-\(id).json"
        } else {
            suffix = "gps-runs-v2.json"
        }
        self.fileURL = root.appendingPathComponent("Strap", isDirectory: true)
            .appendingPathComponent(suffix)
    }
    
    func all() -> [GPSRunRecord] {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            guard let data = try? Data(contentsOf: fileURL),
                  let runs = try? JSONDecoder().decode([GPSRunRecord].self, from: data) else {
                return []
            }
            return runs.sorted { $0.startedAt > $1.startedAt }
        }
        guard let legacy = defaults.data(forKey: key),
              let runs = try? JSONDecoder().decode([GPSRunRecord].self, from: legacy) else { return [] }
        if persist(runs) { defaults.removeObject(forKey: key) }
        return runs.sorted { $0.startedAt > $1.startedAt }
    }
    
    @discardableResult
    private func persist(_ runs: [GPSRunRecord]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(runs)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            return true
        } catch {
            return false
        }
    }
    
    private var currentArchiveReadable: Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return true }
        guard let data = try? Data(contentsOf: fileURL) else { return false }
        return (try? JSONDecoder().decode([GPSRunRecord].self, from: data)) != nil
    }
    
    @discardableResult
    func save(_ record: GPSRunRecord) -> Bool {
        guard currentArchiveReadable else { return false }
        var runs = all()
        if let index = runs.firstIndex(where: { $0.id == record.id }) {
            runs[index] = record
        } else { runs.append(record) }
        return persist(runs)
    }
    
    @discardableResult
    func delete(id: UUID) -> Bool {
        guard currentArchiveReadable else { return false }
        return persist(all().filter { $0.id != id })
    }
}

// MARK: - Calorie Calculation (Shared)

enum Calories {
    struct Coefficients {
        let activeHR: Double
        let activeWeight: Double
        let activeAge: Double
        let activeAlpha: Double
        let restingAlpha: Double
        let restingWeight: Double
        let restingHeight: Double
        let restingAge: Double
    }
    
    static let male = Coefficients(
        activeHR: 0.6309, activeWeight: 0.1988, activeAge: 0.2017, activeAlpha: -55.0969,
        restingAlpha: 88.362, restingWeight: 13.397, restingHeight: 479.9, restingAge: 5.677
    )
    
    static let female = Coefficients(
        activeHR: 0.4472, activeWeight: -0.1263, activeAge: 0.0740, activeAlpha: -20.4022,
        restingAlpha: 447.593, restingWeight: 9.247, restingHeight: 309.8, restingAge: 4.33
    )
    
    static let unspecified = Coefficients(
        activeHR: 0.53905, activeWeight: 0.03625, activeAge: 0.13785, activeAlpha: -37.74955,
        restingAlpha: 267.9775, restingWeight: 11.322, restingHeight: 394.85, restingAge: 5.0035
    )
    
    static let moderateHRRFraction = 0.40
    static let walkingCadenceFloor = 100.0
    static let kJPerMinToKcalPerS = 251.04
    
    static func resolve(_ sex: Sex) -> Coefficients {
        switch sex {
        case .male: return male
        case .female: return female
        case .unspecified: return unspecified
        }
    }
    
    static func bmrKcalPerDay(weightKg: Double, heightCm: Double, age: Double, sex: Sex) -> Double? {
        guard weightKg.isFinite, (30...300).contains(weightKg),
              heightCm.isFinite, (100...250).contains(heightCm),
              age.isFinite, (5...110).contains(age) else { return nil }
        let base = 10 * weightKg + 6.25 * heightCm - 5 * age
        let sexConstant: Double
        switch sex {
        case .male: sexConstant = 5
        case .female: sexConstant = -161
        case .unspecified: sexConstant = -78
        }
        return max(0, base + sexConstant)
    }
    
    static func gateHR(restingHR: Double, maxHR: Double) -> Double? {
        guard restingHR.isFinite, maxHR.isFinite,
              restingHR > 0, maxHR > restingHR else { return nil }
        return restingHR + moderateHRRFraction * (maxHR - restingHR)
    }
    
    static func keytelKcalPerS(hr: Double, maxHR: Double, weightKg: Double, age: Double, sex: Sex) -> Double {
        let c = resolve(sex)
        let capped = min(hr, maxHR)
        let kJPerMin = c.activeHR * capped + c.activeWeight * weightKg + c.activeAge * age + c.activeAlpha
        return max(0, kJPerMin) / kJPerMinToKcalPerS
    }
    
    static func sessionActiveKcal(
        meanHR: Double?,
        steps: Int,
        minutes: Double,
        restingHR: Double,
        maxHR: Double,
        weightKg: Double,
        heightCm: Double,
        age: Double,
        sex: Sex
    ) -> Double? {
        guard minutes > 0, minutes.isFinite,
              let bmr = bmrKcalPerDay(weightKg: weightKg, heightCm: heightCm, age: age, sex: sex),
              let gate = gateHR(restingHR: restingHR, maxHR: maxHR) else { return nil }
        let basalPerMinute = bmr / 1440
        if let meanHR, meanHR.isFinite, (35...220).contains(meanHR), meanHR >= gate {
            let perMinute = keytelKcalPerS(hr: meanHR, maxHR: maxHR, weightKg: weightKg, age: age, sex: sex) * 60
            return max(0, perMinute - basalPerMinute) * minutes
        }
        let cadence = Double(max(0, steps)) / minutes
        guard cadence >= walkingCadenceFloor else { return 0 }
        let met = min(6, 3 + 0.1 * (cadence - walkingCadenceFloor))
        return max(0, met - 1) * basalPerMinute * minutes
    }
}

// MARK: - Karvonen Zones

struct Karvonen {
    static func agePredictedMaxHR(age: Int) -> Double {
        208 - 0.7 * Double(age)
    }
    
    static func zones(restingHR: Double, maxHR: Double) -> [HRZone]? {
        guard restingHR > 0, maxHR > restingHR else { return nil }
        let reserve = maxHR - restingHR
        return [
            HRZone(index: 1, label: "Recovery", minHR: Int(restingHR), maxHR: Int(restingHR + 0.5 * reserve), color: "#007AFF"),
            HRZone(index: 2, label: "Aerobic", minHR: Int(restingHR + 0.5 * reserve), maxHR: Int(restingHR + 0.6 * reserve), color: "#34C759"),
            HRZone(index: 3, label: "Tempo", minHR: Int(restingHR + 0.6 * reserve), maxHR: Int(restingHR + 0.7 * reserve), color: "#FFCC00"),
            HRZone(index: 4, label: "Threshold", minHR: Int(restingHR + 0.7 * reserve), maxHR: Int(restingHR + 0.8 * reserve), color: "#FF9F0A"),
            HRZone(index: 5, label: "VO₂ Max", minHR: Int(restingHR + 0.8 * reserve), maxHR: Int(maxHR), color: "#FF3B30")
        ]
    }
    
    static func zoneIndex(heartRate: Double, zones: [HRZone]) -> Int? {
        for (index, zone) in zones.enumerated() {
            if heartRate >= Double(zone.minHR) && heartRate <= Double(zone.maxHR) {
                return index
            }
        }
        return nil
    }
}

// MARK: - Statistics

struct Stats {
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
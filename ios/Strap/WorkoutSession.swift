import Foundation
import CoreLocation

enum WorkoutPhase: String, Codable, Equatable {
    case idle
    case preparing
    case recording
    case paused
    case saving
    case saved
    case discarded
}

struct WorkoutMetrics: Codable, Equatable {
    var elapsedSeconds: Int = 0
    var distanceMeters: Double = 0
    var averageHeartRate: Int?
    var maximumHeartRate: Int?
    var calories: Int?
    var activityStrain: Double?
    var splits: [WorkoutSplit] = []
    // Optional for backward compatibility with existing saved workouts.
    var steps: Int? = nil
    var cadenceSPM: Double? = nil
    var stepsAreEstimated: Bool? = nil
}

struct WorkoutSplit: Codable, Equatable {
    let index: Int
    let distanceMeters: Double
    let elapsedSeconds: Int
    let averageHeartRate: Int?
}

struct WorkoutRoutePoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let unix: TimeInterval
    let accuracyMeters: Double
    let heartRate: Int?
}

struct WorkoutExportPause: Codable, Equatable {
    let start: Date
    let end: Date
}

struct WorkoutExportHeartRate: Codable, Equatable {
    let unix: TimeInterval
    let bpm: Int
}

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
    // Optional for backward compatibility with existing saved workouts.
    var exportHeartRate: [WorkoutExportHeartRate]? = nil
    var exportPauses: [WorkoutExportPause]? = nil
    var autoDetectionMode: String? = nil
    var allowedTemplateExercises: [String]? = nil

    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }

    var isComplete: Bool {
        phase == .saved || phase == .discarded
    }
}

final class WorkoutHistory {
    private let fileURL: URL
    private let defaults: UserDefaults?
    private let key = "strap.workouts.v1"

    init(defaults: UserDefaults? = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let suffix: String
        if directory == nil, let defaults, defaults !== UserDefaults.standard {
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
        guard let defaults, let legacy = defaults.data(forKey: key),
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

    // A failed read must never be mistaken for an empty archive during a write.
    private func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return nil
        }
    }

    private func writableSessions() throws -> [WorkoutSession] {
        if let bytes = try read(fileURL) { return try JSONDecoder().decode([WorkoutSession].self, from: bytes) }
        guard let original = defaults?.object(forKey: key) else { return [] }
        guard let bytes = original as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode([WorkoutSession].self, from: bytes)
    }

    private var finishURL: URL { fileURL.appendingPathExtension("pending-finish") }

    func pendingFinish() throws -> WorkoutSession? {
        guard let bytes = try read(finishURL) else { return nil }
        let snapshot = try JSONDecoder().decode(WorkoutSession.self, from: bytes)
        guard snapshot.phase == .saved, let end = snapshot.endedAt, end >= snapshot.startedAt else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot
    }

    enum FinishCommit: Equatable { case inserted, alreadyCommitted, rejected }

    // Journal the complete, immutable first stop before attempting the archive.
    // If both writes are unavailable the caller retains its in-memory intent.
    func commitFinish(_ snapshot: WorkoutSession) -> FinishCommit {
        do {
            if let pending = try pendingFinish() {
                guard pending == snapshot else { return .rejected }
            } else {
                try FileManager.default.createDirectory(at: finishURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: finishURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            }
            var sessions = try writableSessions()
            if let existing = sessions.first(where: { $0.id == snapshot.id }) {
                return existing == snapshot ? .alreadyCommitted : .rejected
            }
            sessions.append(snapshot)
            return persist(sessions) ? .inserted : .rejected
        } catch { return .rejected }
    }

    @discardableResult
    func clearPendingFinish(id: UUID) -> Bool {
        do {
            guard let snapshot = try pendingFinish() else { return true }
            guard snapshot.id == id else { return false }
            try FileManager.default.removeItem(at: finishURL)
            return true
        } catch { return false }
    }

    @discardableResult
    func save(_ session: WorkoutSession) -> Bool {
        guard var sessions = try? writableSessions() else { return false }
        if let index = sessions.firstIndex(where: { $0.id == session.id }) { sessions[index] = session }
        else { sessions.append(session) }
        return persist(sessions)
    }

    @discardableResult
    func delete(id: UUID) -> Bool {
        guard let sessions = try? writableSessions() else { return false }
        do {
            if try pendingFinish()?.id == id, !clearPendingFinish(id: id) { return false }
        } catch { return false }
        return persist(sessions.filter { $0.id != id })
    }
}
enum WorkoutGPSAvailability: Equatable {
    case off, servicesDisabled, waitingForPermission, denied, available

    static func resolve(tracking: Bool, servicesEnabled: Bool,
                        authorization: CLAuthorizationStatus) -> Self {
        guard tracking else { return .off }
        guard servicesEnabled else { return .servicesDisabled }
        switch authorization {
        case .authorizedWhenInUse, .authorizedAlways: return .available
        case .notDetermined: return .waitingForPermission
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    var message: String? {
        switch self {
        case .off: return "Route tracking is off"
        case .servicesDisabled: return "Location Services are off"
        case .waitingForPermission: return "Allow location access to record your route"
        case .denied: return "Allow STRAP to use your location in Settings"
        case .available: return nil
        }
    }
}

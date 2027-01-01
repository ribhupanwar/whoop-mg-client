import Foundation

struct GPSRunPoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let unix: TimeInterval
    let accuracyMeters: Double
    var altitudeMeters: Double? = nil
    var verticalAccuracyMeters: Double? = nil

    init(latitude: Double, longitude: Double, unix: TimeInterval, accuracyMeters: Double,
         altitudeMeters: Double? = nil, verticalAccuracyMeters: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.unix = unix
        self.accuracyMeters = accuracyMeters
        self.altitudeMeters = altitudeMeters
        self.verticalAccuracyMeters = verticalAccuracyMeters
    }
}

struct GPSRunRecord: Codable, Identifiable, Equatable {
    struct WatchMetrics: Codable, Equatable {
        let lastHeartRate: Double?
        let activeEnergyKcal: Double?
        let savedToAppleHealth: Bool
        var cadenceSpm: Double? = nil
        var qualifiedStrain: Double? = nil
        var meanHeartRate: Double? = nil
        var heartRateSampleCount: Int? = nil
        var heartRateCoverageSeconds: Double? = nil
    }

    var id: UUID
    let startedAt: Date
    let endedAt: Date
    let movingSeconds: Int
    let distanceMeters: Double
    let splitSeconds: [Int]
    let route: [GPSRunPoint]
    var watchMetrics: WatchMetrics? = nil
    var vo2Observation: RunningVO2Observation? = nil
    var routeSegments: [[GPSRunPoint]]? = nil

    var effectiveRouteSegments: [[GPSRunPoint]] {
        if let routeSegments {
            let nonEmpty = routeSegments.filter { !$0.isEmpty }
            if !nonEmpty.isEmpty { return nonEmpty }
        }
        return route.isEmpty ? [] : [route]
    }

    var paceSecondsPerKM: Double? {
        guard distanceMeters >= 100, movingSeconds > 0 else { return nil }
        return Double(movingSeconds) / (distanceMeters / 1000)
    }
}

/// Routes are stored atomically in Application Support, not in the preferences
/// database. Legacy UserDefaults history is migrated on first read.
final class GPSRunHistory {
    private let defaults: UserDefaults
    private let key = "strap.gps.runs.v1"
    private let fileURL: URL

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Custom test suites must never share the production file.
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
            // A damaged or temporarily unreadable current archive must never
            // be replaced by an older UserDefaults snapshot during migration.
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

    /// Do not mutate a current archive that exists but cannot be decoded.
    /// Returning false lets callers surface a storage error without data loss.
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

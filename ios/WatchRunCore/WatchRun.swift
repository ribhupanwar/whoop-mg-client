import Foundation

struct WatchFix: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let date: Date
    let accuracy: Double
    var elevationMeters: Double?

    init(latitude: Double, longitude: Double, date: Date, accuracy: Double, elevationMeters: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.date = date
        self.accuracy = accuracy
        self.elevationMeters = elevationMeters
    }

    var validCoordinate: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    func distance(to other: Self) -> Double {
        let radians = Double.pi / 180
        let a = pow(sin((other.latitude - latitude) * radians / 2), 2)
            + cos(latitude * radians) * cos(other.latitude * radians)
            * pow(sin((other.longitude - longitude) * radians / 2), 2)
        return 12_742_000 * asin(sqrt(min(1, max(0, a))))
    }

    /// Initial compass bearing in degrees [0, 360) from self to `other`.
    func bearingDegrees(to other: Self) -> Double {
        let rad = Double.pi / 180
        let lat1 = latitude * rad
        let lat2 = other.latitude * rad
        let dLon = (other.longitude - longitude) * rad
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / Double.pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }
}

struct WatchRun: Codable, Identifiable {
    enum Phase: String, Codable { case running, paused, finished }
    let id: UUID
    let startedAt: Date
    var phase: Phase = .running
    var activeSince: Date?
    var accumulated: TimeInterval = 0
    var endedAt: Date?
    var checkpointedAt: Date?
    var distance: Double = 0
    var segments: [[WatchFix]] = [[]]
    var splits: [Int] = []
    var currentPace: Double?
    var heartRate: Double?
    var meanHeartRate: Double?
    var heartRateSampleCount: Int?
    var heartRateCoverageSeconds: Double?
    var calories: Double?
    var cadenceSpm: Double?
    var qualifiedStrain: Double?
    var healthSaved: Bool = false

    init(at date: Date, id: UUID = UUID()) {
        self.id = id
        startedAt = date
        activeSince = date
    }

    func elapsed(at date: Date) -> TimeInterval {
        accumulated + (activeSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    mutating func pause(at date: Date) {
        guard phase == .running else { return }
        accumulated = elapsed(at: date)
        activeSince = nil
        currentPace = nil
        phase = .paused
    }

    mutating func resume(at date: Date) {
        guard phase == .paused else { return }
        activeSince = date
        segments.append([])
        phase = .running
    }

    mutating func finish(at date: Date) {
        guard phase != .finished else { return }
        pause(at: date)
        endedAt = date
        phase = .finished
    }

    @discardableResult
    mutating func accept(_ fix: WatchFix, now: Date) -> Bool {
        guard phase == .running, let activeSince, fix.date >= activeSince,
              fix.validCoordinate, (0...20).contains(fix.accuracy),
              (-1...10).contains(now.timeIntervalSince(fix.date)) else { return false }
        let index = segments.count - 1
        if let previous = segments[index].last {
            let seconds = fix.date.timeIntervalSince(previous.date)
            guard seconds > 0 else { return false }
            if seconds > 15 {
                segments.append([fix])
                currentPace = nil
                return true
            }
            let meters = previous.distance(to: fix)
            guard meters >= max(4, (previous.accuracy + fix.accuracy) / 2),
                  meters / seconds <= 12 else { return false }
            distance += meters
            let pace = 1000 * seconds / meters
            currentPace = currentPace.map { 0.75 * $0 + 0.25 * pace } ?? pace
            if distance >= Double(splits.count + 1) * 1000 {
                splits.append(max(1, Int(elapsed(at: fix.date)) - splits.reduce(0, +)))
            }
        }
        segments[index].append(fix)
        return true
    }
}

struct WatchRunFiles {
    let root: URL

    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask)[0]
        .appendingPathComponent("WatchRuns", isDirectory: true)) {
        self.root = root
    }

    var checkpoint: URL { root.appendingPathComponent("active.json") }
    var outbox: URL { root.appendingPathComponent("outbox", isDirectory: true) }

    func receipt(_ id: String) -> URL {
        root.appendingPathComponent("receipts", isDirectory: true).appendingPathComponent(id + ".json")
    }

    func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    func pendingTransfers(excluding inFlight: Set<String>) -> [(id: String, url: URL)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: outbox,
                                                                includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            let id = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", UUID(uuidString: id) != nil,
                  !inFlight.contains(id) else { return nil }
            return (id, url)
        }
    }

    func acknowledge(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        try? FileManager.default.removeItem(at: outbox.appendingPathComponent(id + ".json"))
    }

    func read<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}

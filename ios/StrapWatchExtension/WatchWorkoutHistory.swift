import Foundation

final class WatchWorkoutHistory {
    private let fileURL: URL
    private let defaults: UserDefaults
    private let key = "strap.watch.workouts.v1"
    
    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let suffix: String
        if directory == nil && defaults !== UserDefaults.standard {
            let idKey = "strap.watch.workout.test.storageID"
            let id = defaults.string(forKey: idKey) ?? UUID().uuidString
            defaults.set(id, forKey: idKey)
            suffix = "watch-workouts-\(id).json"
        } else {
            suffix = "watch-workouts-v1.json"
        }
        self.fileURL = root.appendingPathComponent("StrapWatch", isDirectory: true)
            .appendingPathComponent(suffix)
    }
    
    func all() -> [WatchWorkoutSession] {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            guard let data = try? Data(contentsOf: fileURL),
                  let sessions = try? JSONDecoder().decode([WatchWorkoutSession].self, from: data) else {
                return []
            }
            return sessions.sorted { $0.startedAt > $1.startedAt }
        }
        guard let legacy = defaults.data(forKey: key),
              let sessions = try? JSONDecoder().decode([WatchWorkoutSession].self, from: legacy) else { return [] }
        if persist(sessions) { defaults.removeObject(forKey: key) }
        return sessions.sorted { $0.startedAt > $1.startedAt }
    }
    
    @discardableResult
    private func persist(_ sessions: [WatchWorkoutSession]) -> Bool {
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
        return (try? JSONDecoder().decode([WatchWorkoutSession].self, from: data)) != nil
    }
    
    @discardableResult
    func save(_ session: WatchWorkoutSession) -> Bool {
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
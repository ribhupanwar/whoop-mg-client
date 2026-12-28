#if DEBUG
import Foundation

/// Local diagnostic only, explicitly enabled for synthetic visual fixtures.
/// Captures no sensor values, device identity, user strings or route payloads.
/// File IO is bounded and confined to one utility queue; no UI state is observed
/// or changed by the writer. A missing/failed trace never changes navigation.
final class FixtureTabNavigationTrace: @unchecked Sendable {
    enum Scenario: String, CaseIterable, Sendable {
        case fresh
        case pairFirst = "pair-first"
        case pairRelaunch = "pair-relaunch"

        var argument: String { "--trace-tab-navigation-" + rawValue }
    }

    enum TabName: String, Codable, Sendable {
        case home, health, humans, train, plan, more
    }

    enum PathTop: String, Codable, Sendable {
        case empty, sleepAnalysis, settings, other
    }

    enum EventKind: String, Codable, Sendable {
        case rootAppeared, rootConfigured
        case activeStart, activeEnd, inactive, background
        case barGeometry, viewportGeometry
        case actionEntry, actionIgnored, feedbackReturned, actionAssigned
        case tabChanged, homePathChanged, healthPathChanged, morePathChanged
    }

    struct Snapshot: Codable, Sendable {
        let rootID: UUID
        let tab: TabName
        let requested: TabName?
        let previous: TabName?
        let homeDepth: Int
        let homeTop: PathTop
        let healthDepth: Int
        let moreDepth: Int
        let barTop: Double?
        let viewportWidth: Double?

        init(rootID: UUID, tab: TabName, requested: TabName? = nil, previous: TabName? = nil,
             homeDepth: Int, homeTop: PathTop, healthDepth: Int, moreDepth: Int,
             barTop: Double?, viewportWidth: Double?) {
            self.rootID = rootID
            self.tab = tab
            self.requested = requested
            self.previous = previous
            self.homeDepth = homeDepth
            self.homeTop = homeTop
            self.healthDepth = healthDepth
            self.moreDepth = moreDepth
            self.barTop = barTop.flatMap { $0.isFinite ? $0 : nil }
            self.viewportWidth = viewportWidth.flatMap { $0.isFinite ? $0 : nil }
        }
    }

    struct Record: Codable, Sendable {
        let ordinal: Int
        let uptime: Double
        let event: EventKind
        let snapshot: Snapshot
    }

    static let maximumEvents = 128
    static let maximumBytes = 32 * 1024
    static let cacheDirectory = "STRAPTabNavigationTrace"

    static func scenario(arguments: [String]) -> Scenario? {
        guard arguments.contains("--visual-capture"), arguments.contains("--design-preview"),
              !arguments.contains("--no-design-preview") else { return nil }
        let selectors = arguments.filter { $0.hasPrefix("--trace-tab-navigation-") }
        guard selectors.count == 1 else { return nil }
        return Scenario.allCases.first { $0.argument == selectors[0] }
    }

    static let shared: FixtureTabNavigationTrace? = {
        guard scenario(arguments: ProcessInfo.processInfo.arguments) != nil,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return FixtureTabNavigationTrace(arguments: ProcessInfo.processInfo.arguments,
                                         directory: caches.appendingPathComponent(cacheDirectory, isDirectory: true))
    }()

    let fileURL: URL
    private let directory: URL
    private let queue = DispatchQueue(label: "strap.fixture.tab-navigation-trace", qos: .utility)
    // Reserve before dispatching so even repeated render notifications
    // cannot create an unbounded queue of pending trace work.
    private let admissionLock = NSLock()
    private var admitted = 0
    // All file storage below is used only by queue.
    private var bytes = Data()
    private var count = 0
    private var writable = true
    private var prepared = false

    init?(arguments: [String], directory: URL) {
        guard let scenario = Self.scenario(arguments: arguments) else { return nil }
        self.directory = directory
        fileURL = directory.appendingPathComponent("tab-navigation-\(scenario.rawValue)-\(UUID().uuidString.lowercased()).jsonl")
    }

    func record(_ event: EventKind, snapshot: Snapshot) {
        admissionLock.lock()
        guard admitted < Self.maximumEvents else {
            admissionLock.unlock()
            return
        }
        admitted += 1
        admissionLock.unlock()
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            guard writable, count < Self.maximumEvents else { return }
            let entry = Record(ordinal: count, uptime: uptime, event: event, snapshot: snapshot)
            guard let line = try? JSONEncoder().encode(entry),
                  line.count + 1 <= Self.maximumBytes - bytes.count else { return }
            var updated = bytes
            updated.append(line)
            updated.append(10)
            do {
                if !prepared {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    prepared = true
                }
                try updated.write(to: fileURL, options: .atomic)
                bytes = updated
                count += 1
            } catch {
                // Fail without disturbing the app or retrying a failed write.
                writable = false
            }
        }
    }

    /// Used only by the deterministic source-selected/normal unit test. No UI
    /// or fixture launch path waits for this queue.
    func drainForTesting() { queue.sync {} }
}
#endif

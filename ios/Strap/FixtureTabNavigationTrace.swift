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
        case sleepBack = "sleep-back"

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

    private let writer: FixtureNavigationTraceWriter
    var fileURL: URL { writer.fileURL }

    init?(arguments: [String], directory: URL) {
        guard let scenario = Self.scenario(arguments: arguments) else { return nil }
        writer = FixtureNavigationTraceWriter(directory: directory,
            name: "tab-navigation-\(scenario.rawValue)-\(UUID().uuidString.lowercased()).jsonl",
            maximumEvents: Self.maximumEvents, maximumBytes: Self.maximumBytes)
    }

    func record(_ event: EventKind, snapshot: Snapshot) {
        writer.record { ordinal, uptime in
            try? JSONEncoder().encode(Record(ordinal: ordinal, uptime: uptime, event: event, snapshot: snapshot))
        }
    }

    /// Used only by the deterministic source-selected/normal unit test. No UI
    /// or fixture launch path waits for this queue.
    func drainForTesting() { writer.drainForTesting() }
}

/// The same bounded fixture file sink serves both navigation diagnostics.
/// Encoders accept only the respective typed, immutable snapshots; this sink
/// reads no app state and never lets IO failure affect navigation.
private final class FixtureNavigationTraceWriter: @unchecked Sendable {
    let fileURL: URL
    private let directory: URL
    private let maximumEvents: Int
    private let maximumBytes: Int
    private let queue = DispatchQueue(label: "strap.fixture.navigation-trace", qos: .utility)
    private let admissionLock = NSLock()
    private var admitted = 0
    private var bytes = Data()
    private var count = 0
    private var writable = true
    private var prepared = false

    init(directory: URL, name: String, maximumEvents: Int, maximumBytes: Int) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(name)
        self.maximumEvents = maximumEvents
        self.maximumBytes = maximumBytes
    }

    func record(_ encode: @escaping @Sendable (Int, Double) -> Data?) {
        admissionLock.lock()
        guard admitted < maximumEvents else {
            admissionLock.unlock()
            return
        }
        admitted += 1
        admissionLock.unlock()
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            guard writable, count < maximumEvents else { return }
            guard let line = encode(count, uptime),
                  line.count + 1 <= maximumBytes - bytes.count else { return }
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
                writable = false
            }
        }
    }

    func drainForTesting() { queue.sync {} }
}

#if targetEnvironment(simulator)
/// Redacted evidence for synthetic activity-sheet navigation only. Persist handler
/// entry, assignment and sheet lifecycle independently from test tap logs.
final class FixtureActivitySheetTrace: @unchecked Sendable {
    enum Scenario: String, Equatable, Sendable {
        case prestart, populated, live
    }

    enum EventKind: String, Codable, Equatable, Sendable {
        case screenAppeared = "screen.appeared"
        case screenDisappeared = "screen.disappeared"
        case sceneChanged = "scene.changed"
        case historyTapBefore = "history.tap.before"
        case historyTapAfter = "history.tap.after"
        case selectionChanged = "selection.changed"
        case historyAppeared = "history.appeared"
        case historyDisappeared = "history.disappeared"
        case strainTargetAppeared = "strainTarget.appeared"
        case strainTargetDisappeared = "strainTarget.disappeared"
        case strainTargetDoneBefore = "strainTarget.done.before"
        case strainTargetDoneAfter = "strainTarget.done.after"
    }

    enum Selection: String, Codable, Equatable, Sendable {
        case none, history, strainTarget, workoutOptions
    }

    struct Snapshot: Codable, Equatable, Sendable {
        let screenID: UUID
        let selection: Selection
        let pickerOpen: Bool
        let sceneActive: Bool
        let showsPrestart: Bool
    }

    struct Record: Codable, Sendable {
        let ordinal: Int
        let uptime: Double
        let event: EventKind
        let snapshot: Snapshot
    }

    static let cacheDirectory = "STRAPActivitySheetTrace"
    static let maximumEvents = FixtureTabNavigationTrace.maximumEvents
    static let maximumBytes = FixtureTabNavigationTrace.maximumBytes

    static func scenario(arguments: [String]) -> Scenario? {
        guard arguments.contains("--visual-capture"),
              arguments.contains("--design-preview"),
              arguments.contains("--preview-activity"),
              arguments.filter({ $0 == "--trace-activity-sheet" }).count == 1,
              !arguments.contains("--no-design-preview"),
              !arguments.contains("--activity-countdown-fixture") else { return nil }
        if arguments.contains("--activity-live-fixture") {
            guard arguments.filter({ $0 == "--activity-live-fixture" }).count == 1,
                  !arguments.contains("--activity-history-fixture") else { return nil }
            return .live
        }
        return arguments.contains("--activity-history-fixture") ? .populated : .prestart
    }

    static let shared: FixtureActivitySheetTrace? = {
        guard scenario(arguments: ProcessInfo.processInfo.arguments) != nil,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return FixtureActivitySheetTrace(arguments: ProcessInfo.processInfo.arguments,
            directory: caches.appendingPathComponent(cacheDirectory, isDirectory: true))
    }()

    private let writer: FixtureNavigationTraceWriter
    var fileURL: URL { writer.fileURL }

    init?(arguments: [String], directory: URL) {
        guard let scenario = Self.scenario(arguments: arguments) else { return nil }
        writer = FixtureNavigationTraceWriter(directory: directory,
            name: "activity-sheet-\(scenario.rawValue)-\(UUID().uuidString.lowercased()).jsonl",
            maximumEvents: Self.maximumEvents, maximumBytes: Self.maximumBytes)
    }

    func record(_ event: EventKind, snapshot: Snapshot) {
        writer.record { ordinal, uptime in
            try? JSONEncoder().encode(Record(ordinal: ordinal, uptime: uptime, event: event, snapshot: snapshot))
        }
    }

    func drainForTesting() { writer.drainForTesting() }
}
#endif
#endif

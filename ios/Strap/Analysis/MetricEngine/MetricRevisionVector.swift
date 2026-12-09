import CryptoKit
import Foundation

// Causal Metric Execution Engine V1 - revision primitives.
//
// Pure value types. They hold no physiology: every calculation stays in the
// existing validated algorithms and is injected by the caller.

/// Half-open unix-second interval `[start, end)`. An empty interval overlaps nothing.
struct MetricTimeRange: Codable, Hashable, Sendable {
    let start: Int
    let end: Int

    init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    static func instant(_ unix: Int) -> MetricTimeRange {
        MetricTimeRange(start: unix, end: unix + 1)
    }

    var isEmpty: Bool { end <= start }

    func overlaps(_ other: MetricTimeRange) -> Bool {
        !isEmpty && !other.isEmpty && start < other.end && other.start < end
    }

    func union(_ other: MetricTimeRange) -> MetricTimeRange {
        if isEmpty { return other }
        if other.isEmpty { return self }
        return MetricTimeRange(start: min(start, other.start), end: max(end, other.end))
    }
}

/// The independent input axes a calculation can depend on.
enum MetricRevisionComponent: String, Codable, CaseIterable, Hashable, Sendable {
    case rawSensorArchive
    case sleepPublication
    case manualCorrection
    case sourceIdentity
    case dayBoundary
    case algorithm
    case baseline
    case userConfiguration
}

/// Exact revision of every input axis at one instant. Counters only ever move
/// forward; the descriptive values (device, timezone, algorithm version) are
/// kept alongside so provenance is self-explanatory.
struct MetricRevisionVector: Codable, Hashable, Sendable {
    var rawSensorArchive: Int
    var sleepPublication: Int
    var manualCorrection: Int
    var sourceIdentity: Int
    var dayBoundary: Int
    var algorithm: Int
    var baseline: Int
    var userConfiguration: Int
    var deviceIdentifier: String?
    var timezoneIdentifier: String
    var algorithmVersion: Int

    init(deviceIdentifier: String? = nil,
         timezoneIdentifier: String = TimeZone.current.identifier,
         algorithmVersion: Int = 0) {
        rawSensorArchive = 0
        sleepPublication = 0
        manualCorrection = 0
        sourceIdentity = 0
        dayBoundary = 0
        algorithm = 0
        baseline = 0
        userConfiguration = 0
        self.deviceIdentifier = deviceIdentifier
        self.timezoneIdentifier = timezoneIdentifier
        self.algorithmVersion = algorithmVersion
    }

    subscript(component: MetricRevisionComponent) -> Int {
        get {
            switch component {
            case .rawSensorArchive: return rawSensorArchive
            case .sleepPublication: return sleepPublication
            case .manualCorrection: return manualCorrection
            case .sourceIdentity: return sourceIdentity
            case .dayBoundary: return dayBoundary
            case .algorithm: return algorithm
            case .baseline: return baseline
            case .userConfiguration: return userConfiguration
            }
        }
        set {
            switch component {
            case .rawSensorArchive: rawSensorArchive = newValue
            case .sleepPublication: sleepPublication = newValue
            case .manualCorrection: manualCorrection = newValue
            case .sourceIdentity: sourceIdentity = newValue
            case .dayBoundary: dayBoundary = newValue
            case .algorithm: algorithm = newValue
            case .baseline: baseline = newValue
            case .userConfiguration: userConfiguration = newValue
            }
        }
    }

    /// Descriptive value attached to a component that is not a pure counter.
    func descriptor(for component: MetricRevisionComponent) -> String {
        switch component {
        case .sourceIdentity: return deviceIdentifier ?? ""
        case .dayBoundary: return timezoneIdentifier
        case .algorithm: return String(algorithmVersion)
        default: return ""
        }
    }

    func changedComponents(from other: MetricRevisionVector) -> [MetricRevisionComponent] {
        MetricRevisionComponent.allCases.filter { self[$0] != other[$0] }
    }
}

/// One recorded input change. `range == nil` means the change affects every
/// time range. `ownerDayKey` scopes a sleep correction or publication to the
/// wake day that owns the session, so a night that crosses midnight does not
/// invalidate the neighbouring day.
struct MetricChange: Codable, Hashable, Sendable {
    let component: MetricRevisionComponent
    let revision: Int
    let range: MetricTimeRange?
    let ownerDayKey: String?
    let reason: String
}

/// The payload of one leaf input (for example a sensor-derived value). Its
/// digest is part of the leaf stamp; the revision is what proves identity.
struct MetricLeafPayload: Codable, Hashable, Sendable {
    let outcome: MetricOutcome
    /// Optional digest of richer payload content (for example a stage series).
    let contentDigest: String?

    init(outcome: MetricOutcome, contentDigest: String? = nil) {
        self.outcome = outcome
        self.contentDigest = contentDigest
    }

    var digest: String {
        MetricComputation(outcome: outcome, payloadDigest: contentDigest).outputDigest
    }
}

/// The newest committed leaf payload for one node, with the revision it was
/// committed at. Revisions come from one monotonic sequence per ledger lineage.
struct MetricLeafRecord: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let revision: Int
    let payload: MetricLeafPayload
}

/// Monotonic change journal. The revision a calculation actually used is the
/// newest change that touches its own time range, not a global counter, so
/// unrelated late data never invalidates it.
///
/// Leaf inputs are recorded here too, so a leaf mutation is durable in the same
/// atomic write as every other input change.
struct MetricRevisionLedger: Codable, Equatable, Sendable {
    private(set) var vector: MetricRevisionVector
    private(set) var changes: [MetricChange]
    /// Identity of this ledger lineage. Revisions are only comparable within one
    /// epoch; a ledger created from scratch always starts a new epoch.
    private(set) var epoch: String
    /// Shared monotonic sequence of leaf mutations. Never reused within an epoch.
    private(set) var leafSequence: Int
    /// Newest leaf payload per node.
    private(set) var leafRecords: [MetricLeafRecord]

    init(vector: MetricRevisionVector = MetricRevisionVector(), epoch: String = UUID().uuidString) {
        self.vector = vector
        self.changes = []
        self.epoch = epoch
        self.leafSequence = 0
        self.leafRecords = []
    }

    static func change(_ change: MetricChange, touches range: MetricTimeRange?, ownerDayKey: String?) -> Bool {
        if let owner = change.ownerDayKey, let query = ownerDayKey, owner != query { return false }
        if let queryRange = range, let changeRange = change.range, !queryRange.overlaps(changeRange) { return false }
        return true
    }

    @discardableResult
    mutating func record(_ component: MetricRevisionComponent,
                         range: MetricTimeRange?,
                         ownerDayKey: String? = nil,
                         reason: String) -> MetricChange {
        vector[component] += 1
        let change = MetricChange(component: component, revision: vector[component],
                                  range: range, ownerDayKey: ownerDayKey, reason: reason)
        changes.append(change)
        return change
    }

    @discardableResult
    mutating func recordLateArchive(range: MetricTimeRange) -> MetricChange {
        record(.rawSensorArchive, range: range, reason: "archive")
    }

    @discardableResult
    mutating func recordManualCorrection(range: MetricTimeRange, ownerDayKey: String?) -> MetricChange {
        record(.manualCorrection, range: range, ownerDayKey: ownerDayKey, reason: "manual_correction")
    }

    @discardableResult
    mutating func recordSleepPublication(range: MetricTimeRange, ownerDayKey: String?) -> MetricChange {
        record(.sleepPublication, range: range, ownerDayKey: ownerDayKey, reason: "sleep_publication")
    }

    @discardableResult
    mutating func recordBaseline(range: MetricTimeRange) -> MetricChange {
        record(.baseline, range: range, reason: "baseline")
    }

    @discardableResult
    mutating func recordUserConfiguration(reason: String) -> MetricChange {
        record(.userConfiguration, range: nil, reason: reason)
    }

    @discardableResult
    mutating func setDevice(_ identifier: String?) -> MetricChange? {
        guard identifier != vector.deviceIdentifier else { return nil }
        vector.deviceIdentifier = identifier
        return record(.sourceIdentity, range: nil, reason: "device")
    }

    @discardableResult
    mutating func setTimezone(_ identifier: String) -> MetricChange? {
        guard identifier != vector.timezoneIdentifier else { return nil }
        vector.timezoneIdentifier = identifier
        return record(.dayBoundary, range: nil, reason: "timezone")
    }

    @discardableResult
    mutating func setAlgorithmVersion(_ version: Int) -> MetricChange? {
        guard version != vector.algorithmVersion else { return nil }
        vector.algorithmVersion = version
        return record(.algorithm, range: nil, reason: "algorithm_version")
    }

    /// Commits a new leaf payload for `node`. Every call is a new mutation with a
    /// new revision, even when the payload content is identical to an earlier one.
    @discardableResult
    mutating func recordLeafInput(_ node: MetricNodeID, payload: MetricLeafPayload) -> MetricLeafRecord {
        leafSequence += 1
        let record = MetricLeafRecord(node: node, revision: leafSequence, payload: payload)
        leafRecords.removeAll { $0.node == node }
        leafRecords.append(record)
        return record
    }

    func leafRecord(for node: MetricNodeID) -> MetricLeafRecord? {
        leafRecords.first { $0.node == node }
    }

    /// The stamp a calculation for `node` would capture right now. Revision 0 with
    /// no digest means no leaf input has ever been recorded for that node.
    func leafStamp(for node: MetricNodeID) -> MetricLeafStamp {
        guard let record = leafRecord(for: node) else {
            return MetricLeafStamp(node: node, epoch: epoch, revision: 0, digest: nil)
        }
        return MetricLeafStamp(node: node, epoch: epoch, revision: record.revision, digest: record.payload.digest)
    }

    /// Newest revision of `component` that touches `range` (0 = never changed).
    func effectiveRevision(_ component: MetricRevisionComponent,
                           over range: MetricTimeRange?,
                           ownerDayKey: String? = nil) -> Int {
        var result = 0
        for change in changes where change.component == component {
            if Self.change(change, touches: range, ownerDayKey: ownerDayKey) {
                result = max(result, change.revision)
            }
        }
        return result
    }

    /// Bounds journal growth. Old entries collapse into one global floor per
    /// component, which can only over-invalidate, never under-invalidate.
    mutating func compact(maxEntries: Int = 2_048) {
        let limit = max(16, maxEntries)
        guard changes.count > limit else { return }
        let dropCount = changes.count - limit / 2
        var floors: [MetricRevisionComponent: Int] = [:]
        for change in changes.prefix(dropCount) {
            floors[change.component] = max(floors[change.component] ?? 0, change.revision)
        }
        let kept = Array(changes.dropFirst(dropCount))
        let floorChanges = MetricRevisionComponent.allCases.compactMap { component -> MetricChange? in
            guard let revision = floors[component] else { return nil }
            return MetricChange(component: component, revision: revision, range: nil,
                                ownerDayKey: nil, reason: "compacted")
        }
        changes = floorChanges + kept
    }
}

/// Canonical SHA-256 builder. Integers are little-endian, strings are length
/// prefixed, -0.0 and NaN are normalised, so equal inputs hash equally.
struct MetricDigest {
    private var hasher = SHA256()

    init(tag: UInt8) {
        hasher.update(data: Data([tag]))
    }

    mutating func add(_ value: Int) {
        var le = Int64(value).littleEndian
        hasher.update(data: withUnsafeBytes(of: &le) { Data($0) })
    }

    mutating func add(_ value: Bool) {
        hasher.update(data: Data([value ? 1 : 0]))
    }

    mutating func add(_ value: String) {
        let bytes = Array(value.utf8)
        add(bytes.count)
        hasher.update(data: Data(bytes))
    }

    mutating func add(_ value: Double) {
        let bits: UInt64 = value.isNaN ? Double.nan.bitPattern : (value == 0 ? (0.0).bitPattern : value.bitPattern)
        var le = bits.littleEndian
        hasher.update(data: withUnsafeBytes(of: &le) { Data($0) })
    }

    mutating func add(optional value: String?) {
        if let value {
            add(true)
            add(value)
        } else {
            add(false)
        }
    }

    func finalize() -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

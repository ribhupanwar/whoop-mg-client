import Foundation

/// Typed metric kinds. Every dependency edge points from a lower `rank` to a
/// higher one, so ordering by rank is a valid topological order.
enum MetricNodeKind: String, Codable, CaseIterable, Hashable, Sendable {
    case sleepSession
    case sleepScore
    case overnightHRV
    case restingHR
    case respiratoryRate
    case hrvBaseline
    case rhrBaseline
    case recovery
    case strain
    case steps
    case calories
    case stress

    var rank: Int {
        switch self {
        case .sleepSession, .strain, .steps, .calories, .stress: return 0
        case .sleepScore, .overnightHRV, .restingHR, .respiratoryRate: return 1
        case .hrvBaseline, .rhrBaseline: return 2
        case .recovery: return 3
        }
    }

    var isSleepRecoveryFamily: Bool {
        switch self {
        case .sleepSession, .sleepScore, .overnightHRV, .restingHR, .respiratoryRate,
             .hrvBaseline, .rhrBaseline, .recovery:
            return true
        case .strain, .steps, .calories, .stress:
            return false
        }
    }
}

/// A metric for one physiological (wake / calendar) day.
struct MetricNodeID: Codable, Hashable, Sendable, CustomStringConvertible {
    let kind: MetricNodeKind
    let dayKey: String
    var description: String { "\(kind.rawValue)@\(dayKey)" }
}

/// One calendar day as unix bounds `[start, end)`, derived with calendar
/// arithmetic so DST days keep their real length.
struct MetricDayAnchor: Hashable, Sendable {
    let key: String
    let start: Int
    let end: Int

    /// Same slot iteration as `MetricTimeline.make`: consecutive days ending on `date`.
    static func trailing(endingAt date: Date, count: Int, calendar: Calendar) -> [MetricDayAnchor] {
        guard count > 0 else { return [] }
        let end = calendar.startOfDay(for: date)
        var anchors: [MetricDayAnchor] = []
        for offset in 0..<count {
            guard let day = calendar.date(byAdding: .day, value: offset - count + 1, to: end),
                  let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            anchors.append(MetricDayAnchor(key: JournalStore.dayKey(for: day, calendar: calendar),
                                           start: Int(day.timeIntervalSince1970),
                                           end: Int(next.timeIntervalSince1970)))
        }
        return anchors
    }
}

struct MetricNodeSpec: Hashable, Sendable {
    let id: MetricNodeID
    let components: Set<MetricRevisionComponent>
    let inputRange: MetricTimeRange
    let upstream: [MetricNodeID]
    /// Explicitly declared optional upstream nodes. A missing optional dependency
    /// is `notApplicable`. Every other upstream node is REQUIRED: its absence is
    /// `missing` and blocks settlement.
    let optionalUpstream: Set<MetricNodeID>

    func isRequired(_ node: MetricNodeID) -> Bool { !optionalUpstream.contains(node) }
}

/// Explicit, typed dependency graph over a window of consecutive days.
///
/// - Sleep correction reaches the night's score/HRV/RHR/respiration, the
///   rolling baselines whose prior-N-day window contains that night, and the
///   recoveries that consume them. Strain, steps, calories and stress do not.
/// - Baselines only see earlier days (`key < dayKey`), as in
///   `MetricTimeline.comparison`. Those earlier nights are OPTIONAL: a night
///   with no data is not applicable to the baseline, not a missing requirement.
/// - A night window runs from 12 h before the wake day to the end of the wake
///   day, so late data after midnight is attributed to the right wall-clock
///   day. Raw-archive changes there are conservative (evening data touches
///   both neighbouring nights); sleep corrections are scoped by owner day.
struct MetricDependencyGraph: Sendable {
    static let nightLeadSeconds = 12 * 3600

    let anchors: [MetricDayAnchor]
    let baselineWindowDays: Int
    private let specs: [MetricNodeID: MetricNodeSpec]
    private let childrenByNode: [MetricNodeID: [MetricNodeID]]
    private let dayIndexByKey: [String: Int]

    init(anchors: [MetricDayAnchor],
         calendar: Calendar = .current,
         baselineWindowDays: Int = DailyAnalysis.rollingBaselineDays) {
        let window = max(1, baselineWindowDays)
        self.anchors = anchors
        self.baselineWindowDays = window
        var index: [String: Int] = [:]
        for (offset, anchor) in anchors.enumerated() { index[anchor.key] = offset }
        self.dayIndexByKey = index

        var built: [MetricNodeID: MetricNodeSpec] = [:]
        for anchor in anchors {
            let nightRange = MetricTimeRange(start: anchor.start - Self.nightLeadSeconds, end: anchor.end)
            let dayRange = MetricTimeRange(start: anchor.start, end: anchor.end)
            let windowStart = Self.windowStart(before: anchor, days: window, calendar: calendar)
            let prior = anchors.filter { $0.start >= windowStart && $0.start < anchor.start }
            let baselineRange = MetricTimeRange(start: windowStart, end: anchor.start)
            let recoveryRange = MetricTimeRange(start: windowStart, end: anchor.end)
            for kind in MetricNodeKind.allCases {
                let upstream: [MetricNodeID]
                let range: MetricTimeRange
                var optionalDeps: Set<MetricNodeID> = []
                switch kind {
                case .sleepSession:
                    upstream = []
                    range = nightRange
                case .sleepScore, .overnightHRV, .restingHR, .respiratoryRate:
                    upstream = [MetricNodeID(kind: .sleepSession, dayKey: anchor.key)]
                    range = nightRange
                case .hrvBaseline:
                    upstream = prior.map { MetricNodeID(kind: .overnightHRV, dayKey: $0.key) }
                    optionalDeps = Set(upstream)
                    range = baselineRange
                case .rhrBaseline:
                    upstream = prior.map { MetricNodeID(kind: .restingHR, dayKey: $0.key) }
                    optionalDeps = Set(upstream)
                    range = baselineRange
                case .recovery:
                    upstream = [
                        MetricNodeID(kind: .overnightHRV, dayKey: anchor.key),
                        MetricNodeID(kind: .restingHR, dayKey: anchor.key),
                        MetricNodeID(kind: .respiratoryRate, dayKey: anchor.key),
                        MetricNodeID(kind: .sleepScore, dayKey: anchor.key),
                        MetricNodeID(kind: .hrvBaseline, dayKey: anchor.key),
                        MetricNodeID(kind: .rhrBaseline, dayKey: anchor.key)
                    ]
                    range = recoveryRange
                case .strain, .steps, .calories, .stress:
                    upstream = []
                    range = dayRange
                }
                let nodeID = MetricNodeID(kind: kind, dayKey: anchor.key)
                built[nodeID] = MetricNodeSpec(id: nodeID, components: Self.components(for: kind),
                                               inputRange: range, upstream: upstream,
                                               optionalUpstream: optionalDeps)
            }
        }
        self.specs = built
        var children: [MetricNodeID: [MetricNodeID]] = [:]
        for spec in built.values {
            for up in spec.upstream { children[up, default: []].append(spec.id) }
        }
        self.childrenByNode = children
    }

    private static func windowStart(before anchor: MetricDayAnchor, days: Int, calendar: Calendar) -> Int {
        let day = Date(timeIntervalSince1970: TimeInterval(anchor.start))
        if let earlier = calendar.date(byAdding: .day, value: -days, to: day) {
            return Int(earlier.timeIntervalSince1970)
        }
        return anchor.start - days * 86_400
    }

    /// Inputs a node reads directly. Downstream sleep-family nodes depend on
    /// their upstream nodes through graph edges, not on `sleepPublication`.
    private static func components(for kind: MetricNodeKind) -> Set<MetricRevisionComponent> {
        switch kind {
        case .sleepSession:
            return [.rawSensorArchive, .manualCorrection, .sleepPublication, .sourceIdentity, .dayBoundary, .algorithm]
        case .sleepScore:
            return [.userConfiguration, .dayBoundary, .algorithm]
        case .overnightHRV, .restingHR, .respiratoryRate:
            return [.rawSensorArchive, .sourceIdentity, .dayBoundary, .algorithm]
        case .hrvBaseline, .rhrBaseline:
            return [.baseline, .dayBoundary, .algorithm]
        case .recovery:
            return [.baseline, .userConfiguration, .dayBoundary, .algorithm]
        case .strain, .calories:
            return [.rawSensorArchive, .sourceIdentity, .userConfiguration, .dayBoundary, .algorithm]
        case .steps:
            return [.rawSensorArchive, .sourceIdentity, .dayBoundary, .algorithm]
        case .stress:
            return [.rawSensorArchive, .sourceIdentity, .baseline, .dayBoundary, .algorithm]
        }
    }

    var latestDayKey: String? { anchors.last?.key }

    var nodeIDs: [MetricNodeID] { executionOrder(Set(specs.keys)) }

    func spec(for node: MetricNodeID) -> MetricNodeSpec? { specs[node] }

    func upstream(of node: MetricNodeID) -> [MetricNodeID] { specs[node]?.upstream ?? [] }

    func downstream(of node: MetricNodeID) -> [MetricNodeID] { childrenByNode[node] ?? [] }

    func dayIndex(of key: String) -> Int { dayIndexByKey[key] ?? Int.max }

    /// Nodes that read the changed input directly.
    func directlyAffected(by change: MetricChange) -> Set<MetricNodeID> {
        var result = Set<MetricNodeID>()
        for (id, spec) in specs where spec.components.contains(change.component) {
            if MetricRevisionLedger.change(change, touches: spec.inputRange, ownerDayKey: id.dayKey) {
                result.insert(id)
            }
        }
        return result
    }

    /// Direct nodes plus everything transitively downstream of them.
    func affectedNodes(by change: MetricChange) -> Set<MetricNodeID> {
        downstreamClosure(of: directlyAffected(by: change))
    }

    func downstreamClosure(of seeds: Set<MetricNodeID>) -> Set<MetricNodeID> {
        var visited = seeds
        var stack = Array(seeds)
        while let next = stack.popLast() {
            for child in childrenByNode[next] ?? [] where !visited.contains(child) {
                visited.insert(child)
                stack.append(child)
            }
        }
        return visited
    }

    /// Dependencies first, then oldest day first.
    func executionOrder(_ nodes: Set<MetricNodeID>) -> [MetricNodeID] {
        nodes.sorted { lhs, rhs in
            if lhs.kind.rank != rhs.kind.rank { return lhs.kind.rank < rhs.kind.rank }
            let l = dayIndex(of: lhs.dayKey)
            let r = dayIndex(of: rhs.dayKey)
            if l != r { return l < r }
            return lhs.kind.rawValue < rhs.kind.rawValue
        }
    }
}

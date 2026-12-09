import Foundation

/// Cooperative cancellation. A cancelled calculation can never publish.
final class MetricCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

struct MetricCancelled: Error {}

enum MetricStaleReason: Hashable, Sendable {
    case unknownNode
    case inputRangeChanged
    case componentChanged(MetricRevisionComponent, captured: Int, current: Int)
    case upstreamChanged(MetricNodeID)
}

struct MetricGroupItem: Sendable {
    let snapshot: MetricSnapshot
    let computation: MetricComputation
}

enum MetricPublishOutcome: Equatable, Sendable {
    /// `changedNodes` are the nodes whose output digest actually changed.
    case published(generation: Int, changedNodes: [MetricNodeID])
    case rejectedStale([MetricNodeID: [MetricStaleReason]])
    case rejectedCancelled([MetricNodeID])
    case rejectedPersistence(String)
}

enum MetricFreshness: Equatable, Sendable {
    case missing
    case current
    case stale([MetricStaleReason])
}

struct MetricChangeEffect: Equatable, Sendable {
    let change: MetricChange?
    let affected: Set<MetricNodeID>
}

/// One consistent generation of published results. Home, history and detail
/// screens read the same view, so they cannot disagree.
struct MetricPublishedView: Sendable {
    let generation: Int
    let results: [MetricNodeID: MetricPublishedResult]

    func outcome(_ node: MetricNodeID) -> MetricOutcome? { results[node]?.outcome }
}

/// Durable sink invoked inside the commit. If it throws, nothing is committed.
protocol MetricPublicationPersistence: AnyObject {
    func persist(results: [MetricPublishedResult], ledger: MetricRevisionLedger) throws
}

/// Compare-and-publish. Input revisions are verified and results committed
/// under one lock, so a correction that lands during a calculation either
/// rejects the stale result or is fully visible to the next snapshot.
final class MetricPublicationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var graph: MetricDependencyGraph
    private var ledger: MetricRevisionLedger
    private var results: [MetricNodeID: MetricPublishedResult]
    private var generation: Int
    private let persistence: MetricPublicationPersistence?
    private let clock: () -> Int

    init(graph: MetricDependencyGraph,
         ledger: MetricRevisionLedger = MetricRevisionLedger(),
         restored: [MetricPublishedResult] = [],
         generation: Int = 0,
         persistence: MetricPublicationPersistence? = nil,
         clock: @escaping () -> Int = { Int(Date().timeIntervalSince1970) }) {
        self.graph = graph
        self.ledger = ledger
        var map: [MetricNodeID: MetricPublishedResult] = [:]
        for result in restored { map[result.node] = result }
        self.results = map
        self.generation = generation
        self.persistence = persistence
        self.clock = clock
    }

    // MARK: Inputs

    /// Records an input change atomically with respect to publication.
    @discardableResult
    func apply(_ mutation: (inout MetricRevisionLedger) -> MetricChange?) -> MetricChangeEffect {
        lock.lock()
        defer { lock.unlock() }
        guard let change = mutation(&ledger) else {
            return MetricChangeEffect(change: nil, affected: [])
        }
        ledger.compact()
        return MetricChangeEffect(change: change, affected: graph.affectedNodes(by: change))
    }

    /// Day rollover or timezone change. Published results are kept.
    func updateGraph(_ newGraph: MetricDependencyGraph) {
        lock.lock()
        graph = newGraph
        lock.unlock()
    }

    func currentGraph() -> MetricDependencyGraph {
        lock.lock()
        defer { lock.unlock() }
        return graph
    }

    func currentLedger() -> MetricRevisionLedger {
        lock.lock()
        defer { lock.unlock() }
        return ledger
    }

    var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    // MARK: Reads

    func published(_ node: MetricNodeID) -> MetricPublishedResult? {
        lock.lock()
        defer { lock.unlock() }
        return results[node]
    }

    func consistentView() -> MetricPublishedView {
        lock.lock()
        defer { lock.unlock() }
        return MetricPublishedView(generation: generation, results: results)
    }

    func freshness(of node: MetricNodeID) -> MetricFreshness {
        lock.lock()
        defer { lock.unlock() }
        guard let result = results[node] else { return .missing }
        let provenance = result.provenance
        let reasons = staleness(node: node, inputRange: provenance.inputRange,
                                effective: provenance.effectiveRevisions,
                                upstream: provenance.upstream, group: [:])
        return reasons.isEmpty ? .current : .stale(reasons)
    }

    // MARK: Capture

    /// Captures a node's exact inputs. `provisionalUpstream` supplies digests
    /// for same-group upstream results that are not published yet;
    /// `pendingUpstream` marks upstream work still queued (result is provisional).
    func capture(_ node: MetricNodeID,
                 inputPayloadDigest: String? = nil,
                 provisionalUpstream: [MetricUpstreamStamp] = [],
                 pendingUpstream: Set<MetricNodeID> = []) -> MetricSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let spec = graph.spec(for: node) else { return nil }
        let stamps = spec.upstream.map { (up: MetricNodeID) -> MetricUpstreamStamp in
            if let override = provisionalUpstream.first(where: { $0.node == up }) { return override }
            return MetricUpstreamStamp(node: up, digest: results[up]?.provenance.outputDigest)
        }
        let provisional = spec.upstream.contains { pendingUpstream.contains($0) }
        return MetricSnapshot.make(spec: spec, ledger: ledger, upstream: stamps,
                                   inputPayloadDigest: inputPayloadDigest, isProvisional: provisional)
    }

    func staleness(of snapshot: MetricSnapshot) -> [MetricStaleReason] {
        lock.lock()
        defer { lock.unlock() }
        return staleness(node: snapshot.node, inputRange: snapshot.inputRange,
                         effective: snapshot.effectiveEntries, upstream: snapshot.upstream, group: [:])
    }

    // MARK: Publish

    /// Atomic group commit: every snapshot is verified first; if any is stale
    /// or the token is cancelled, nothing is committed.
    func publish(_ items: [MetricGroupItem], token: MetricCancellationToken? = nil) -> MetricPublishOutcome {
        lock.lock()
        defer { lock.unlock() }
        if items.isEmpty { return .published(generation: generation, changedNodes: []) }
        if token?.isCancelled == true {
            return .rejectedCancelled(items.map { $0.snapshot.node })
        }

        let group = Dictionary(items.map { ($0.snapshot.node, $0.computation.outputDigest) },
                               uniquingKeysWith: { _, last in last })
        var stale: [MetricNodeID: [MetricStaleReason]] = [:]
        for item in items {
            let snapshot = item.snapshot
            let reasons = staleness(node: snapshot.node, inputRange: snapshot.inputRange,
                                    effective: snapshot.effectiveEntries,
                                    upstream: snapshot.upstream, group: group)
            if !reasons.isEmpty { stale[snapshot.node] = reasons }
        }
        if !stale.isEmpty { return .rejectedStale(stale) }

        var changed: [MetricNodeID] = []
        for item in items {
            let previous = results[item.snapshot.node]?.provenance.outputDigest
            if previous != item.computation.outputDigest { changed.append(item.snapshot.node) }
        }
        let nextGeneration = changed.isEmpty ? generation : generation + 1
        let now = clock()
        let committed = items.map { item -> MetricPublishedResult in
            let provenance = MetricProvenance(snapshot: item.snapshot, computation: item.computation,
                                              publicationGeneration: nextGeneration, publishedAtUnix: now)
            return MetricPublishedResult(node: item.snapshot.node, outcome: item.computation.outcome,
                                         provenance: provenance)
        }
        do {
            try persistence?.persist(results: committed, ledger: ledger)
        } catch {
            return .rejectedPersistence(String(describing: error))
        }
        for result in committed { results[result.node] = result }
        generation = nextGeneration
        return .published(generation: nextGeneration, changedNodes: changed)
    }

    // MARK: Verification (lock held by caller)

    private func staleness(node: MetricNodeID,
                           inputRange: MetricTimeRange,
                           effective: [MetricRevisionEntry],
                           upstream: [MetricUpstreamStamp],
                           group: [MetricNodeID: String]) -> [MetricStaleReason] {
        guard let spec = graph.spec(for: node) else { return [.unknownNode] }
        var reasons: [MetricStaleReason] = []
        if spec.inputRange != inputRange { reasons.append(.inputRangeChanged) }
        if Set(spec.upstream) != Set(upstream.map { $0.node }) { reasons.append(.inputRangeChanged) }
        for entry in effective {
            let current = ledger.effectiveRevision(entry.component, over: spec.inputRange,
                                                   ownerDayKey: node.dayKey)
            if current != entry.revision {
                reasons.append(.componentChanged(entry.component, captured: entry.revision, current: current))
            }
        }
        for stamp in upstream {
            let expected: String? = group[stamp.node] ?? results[stamp.node]?.provenance.outputDigest
            if expected != stamp.digest { reasons.append(.upstreamChanged(stamp.node)) }
        }
        return reasons
    }
}

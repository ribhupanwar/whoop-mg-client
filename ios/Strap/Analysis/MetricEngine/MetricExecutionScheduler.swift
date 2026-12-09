import Foundation

/// Lower raw value runs first. Current-night Sleep/Recovery never waits for
/// historical reconciliation: priority is not blocked by dependencies, a
/// current result built on still-pending history is flagged provisional and is
/// replaced as soon as that history publishes a different value.
enum MetricPriority: Int, Comparable, Sendable {
    case currentNight = 0
    case foreground = 1
    case historical = 2

    static func < (lhs: MetricPriority, rhs: MetricPriority) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Sleep/Recovery family for today and yesterday (covers midnight rollover)
    /// is current-night; other metrics for today are foreground; the rest is history.
    static func classify(_ node: MetricNodeID, graph: MetricDependencyGraph) -> MetricPriority {
        guard let today = graph.anchors.last?.key else { return .historical }
        let recent = graph.anchors.suffix(2).map { $0.key }
        if node.kind.isSleepRecoveryFamily && recent.contains(node.dayKey) { return .currentNight }
        if node.dayKey == today { return .foreground }
        return .historical
    }
}

/// What a calculation may read. Upstream values come from same-group results
/// not yet published first, then from the published store.
struct MetricComputeContext {
    let token: MetricCancellationToken
    private let provisional: [MetricNodeID: MetricOutcome]
    private let lookup: (MetricNodeID) -> MetricOutcome?

    init(token: MetricCancellationToken,
         provisional: [MetricNodeID: MetricOutcome],
         lookup: @escaping (MetricNodeID) -> MetricOutcome?) {
        self.token = token
        self.provisional = provisional
        self.lookup = lookup
    }

    func upstreamOutcome(_ node: MetricNodeID) -> MetricOutcome? {
        provisional[node] ?? lookup(node)
    }
}

enum MetricRequestDisposition: Equatable, Sendable {
    case queued
    case coalesced
    case upgraded
    case reused
    case rerunAfterInFlight
    case unknownNode
}

enum MetricRunOutcome: Equatable, Sendable {
    case published(node: MetricNodeID, changedOutput: Bool)
    case reused(MetricNodeID)
    case rejectedStale(MetricNodeID)
    case cancelled(MetricNodeID)
    case failed(MetricNodeID, String)
    case persistenceFailed(MetricNodeID, String)

    var node: MetricNodeID {
        switch self {
        case .published(let node, _): return node
        case .reused(let node), .rejectedStale(let node), .cancelled(let node): return node
        case .failed(let node, _), .persistenceFailed(let node, _): return node
        }
    }
}

enum MetricGroupRunOutcome: Equatable, Sendable {
    case published(generation: Int, changedNodes: [MetricNodeID])
    case rejectedStale(stale: Set<MetricNodeID>, requeued: Set<MetricNodeID>)
    case cancelled
    case failed(MetricNodeID, String)
    case persistenceFailed(String)
}

struct MetricSchedulerStats: Equatable, Sendable {
    var computeCount = 0
    var reuseCount = 0
    var memoHits = 0
    var coalescedCount = 0
    var staleRejections = 0
    var cancellations = 0
    var publishedCount = 0
}

/// Dependency-aware incremental executor over `MetricPublicationGate`.
///
/// - Duplicate requests coalesce; valid results (same snapshot fingerprint) are reused.
/// - An input change enqueues only affected nodes that already have results;
///   early cutoff then reuses downstream nodes whose inputs did not really change.
/// - Stale or cancelled work is rejected by the gate and only that node is requeued.
///
/// Work is driven by `runNext` / `drain` so it is deterministic. Compute runs
/// without any lock held, so a correction may arrive mid-calculation.
final class MetricExecutionScheduler: @unchecked Sendable {
    typealias Compute = (MetricSnapshot, MetricComputeContext) throws -> MetricComputation

    private struct Pending {
        var priority: MetricPriority
        var sequence: Int
        var force: Bool
    }

    private struct InFlight {
        var snapshot: MetricSnapshot?
        let token: MetricCancellationToken
    }

    private let gate: MetricPublicationGate
    private let compute: Compute
    private let payloadDigest: ((MetricNodeID) -> String?)?
    private let memoLimit: Int
    private let lock = NSLock()
    private var pending: [MetricNodeID: Pending] = [:]
    private var inFlight: [MetricNodeID: InFlight] = [:]
    private var sequence = 0
    private var epoch = 0
    private var memo: [String: MetricComputation] = [:]
    private var memoOrder: [String] = []
    private var counters = MetricSchedulerStats()

    init(gate: MetricPublicationGate,
         memoLimit: Int = 256,
         payloadDigest: ((MetricNodeID) -> String?)? = nil,
         compute: @escaping Compute) {
        self.gate = gate
        self.memoLimit = max(8, memoLimit)
        self.payloadDigest = payloadDigest
        self.compute = compute
    }

    // MARK: Introspection

    var stats: MetricSchedulerStats {
        lock.lock()
        defer { lock.unlock() }
        return counters
    }

    var pendingNodes: Set<MetricNodeID> {
        lock.lock()
        defer { lock.unlock() }
        return Set(pending.keys)
    }

    // MARK: Requests and input changes

    @discardableResult
    func request(_ node: MetricNodeID, priority: MetricPriority? = nil, force: Bool = false) -> MetricRequestDisposition {
        let graph = gate.currentGraph()
        guard graph.spec(for: node) != nil else { return .unknownNode }
        let resolved = priority ?? MetricPriority.classify(node, graph: graph)
        if !force && isReusable(node) {
            lock.lock()
            counters.reuseCount += 1
            lock.unlock()
            return .reused
        }
        lock.lock()
        defer { lock.unlock() }
        if let flight = inFlight[node] {
            let stale = flight.snapshot.map { !gate.staleness(of: $0).isEmpty } ?? false
            if !stale && !force {
                counters.coalescedCount += 1
                return .coalesced
            }
            flight.token.cancel()
            counters.cancellations += 1
            enqueueLocked(node, priority: resolved, force: force)
            return .rerunAfterInFlight
        }
        return enqueueLocked(node, priority: resolved, force: force)
    }

    /// Records an input change, cancels affected in-flight work and enqueues
    /// replacement computation only for affected nodes that already have
    /// results (or are queued / running). Returns every affected node.
    @discardableResult
    func apply(_ mutation: (inout MetricRevisionLedger) -> MetricChange?) -> Set<MetricNodeID> {
        let effect = gate.apply(mutation)
        guard effect.change != nil else { return [] }
        let graph = gate.currentGraph()
        lock.lock()
        defer { lock.unlock() }
        for node in effect.affected {
            let running = inFlight[node]
            if let running {
                running.token.cancel()
                counters.cancellations += 1
            }
            if pending[node] != nil || running != nil || gate.published(node) != nil {
                enqueueLocked(node, priority: MetricPriority.classify(node, graph: graph), force: false)
            }
        }
        return effect.affected
    }

    /// Day rollover or timezone change. Published results are kept.
    func updateGraph(_ graph: MetricDependencyGraph) {
        gate.updateGraph(graph)
    }

    /// Drops queued work and cancels running work without requeueing it.
    func cancelAll() {
        lock.lock()
        epoch += 1
        pending.removeAll()
        for flight in inFlight.values { flight.token.cancel() }
        counters.cancellations += inFlight.count
        lock.unlock()
    }

    // MARK: Execution

    @discardableResult
    func runNext(upTo limit: MetricPriority = .historical) -> MetricRunOutcome? {
        let graph = gate.currentGraph()
        guard let job = popNext(limit: limit, graph: graph) else { return nil }
        return execute(job.node, priority: job.priority, force: job.force)
    }

    @discardableResult
    func drain(maxJobs: Int = 10_000, upTo limit: MetricPriority = .historical) -> [MetricRunOutcome] {
        var outcomes: [MetricRunOutcome] = []
        var remaining = max(0, maxJobs)
        while remaining > 0, let outcome = runNext(upTo: limit) {
            outcomes.append(outcome)
            remaining -= 1
        }
        return outcomes
    }

    /// Computes related nodes in dependency order and publishes them in one
    /// atomic commit (for example the current night's Sleep and Recovery).
    /// If any member is stale, nothing is committed; only the stale members and
    /// their in-group dependents are requeued, valid computations are memoised.
    @discardableResult
    func runGroup(_ requested: Set<MetricNodeID>, force: Bool = false) -> MetricGroupRunOutcome {
        let graph = gate.currentGraph()
        let ordered = graph.executionOrder(requested.filter { graph.spec(for: $0) != nil })
        guard !ordered.isEmpty else {
            return .published(generation: gate.currentGeneration, changedNodes: [])
        }
        let group = Set(ordered)
        let token = MetricCancellationToken()
        lock.lock()
        let epochAtStart = epoch
        let pendingOutside = Set(pending.keys).subtracting(group)
        for node in ordered {
            inFlight[node] = InFlight(snapshot: nil, token: token)
            pending.removeValue(forKey: node)
        }
        lock.unlock()
        defer {
            lock.lock()
            for node in ordered { inFlight.removeValue(forKey: node) }
            lock.unlock()
        }

        var items: [MetricGroupItem] = []
        var stamps: [MetricUpstreamStamp] = []
        var outcomes: [MetricNodeID: MetricOutcome] = [:]
        for node in ordered {
            guard let snapshot = gate.capture(node, inputPayloadDigest: payloadDigest?(node),
                                              provisionalUpstream: stamps,
                                              pendingUpstream: pendingOutside) else {
                return .failed(node, "unknown node")
            }
            let computation: MetricComputation
            var reused = false
            if !force, let existing = gate.published(node), !existing.provenance.isProvisional,
               existing.provenance.snapshotFingerprint == snapshot.fingerprint {
                computation = MetricComputation(outcome: existing.outcome,
                                                payloadDigest: existing.provenance.payloadDigest)
                reused = true
                lock.lock()
                counters.reuseCount += 1
                lock.unlock()
            } else if let memoized = memoLookup(snapshot.fingerprint) {
                computation = memoized
            } else {
                lock.lock()
                counters.computeCount += 1
                lock.unlock()
                let context = makeContext(token: token, provisional: outcomes)
                do {
                    computation = try compute(snapshot, context)
                } catch is MetricCancelled {
                    requeue(group, graph: graph, epochAtStart: epochAtStart)
                    return .cancelled
                } catch {
                    return .failed(node, String(describing: error))
                }
                memoStore(snapshot.fingerprint, computation)
            }
            outcomes[node] = computation.outcome
            stamps.append(MetricUpstreamStamp(node: node, digest: computation.outputDigest))
            if !reused { items.append(MetricGroupItem(snapshot: snapshot, computation: computation)) }
        }

        if token.isCancelled {
            requeue(group, graph: graph, epochAtStart: epochAtStart)
            return .cancelled
        }
        switch gate.publish(items, token: token) {
        case .published(let generation, let changed):
            lock.lock()
            counters.publishedCount += items.count
            lock.unlock()
            for node in changed { scheduleDigestDependents(of: node) }
            return .published(generation: generation, changedNodes: changed)
        case .rejectedStale(let reasons):
            let stale = Set(reasons.keys)
            let replacements = graph.downstreamClosure(of: stale).intersection(group)
            lock.lock()
            counters.staleRejections += stale.count
            lock.unlock()
            requeue(replacements, graph: graph, epochAtStart: epochAtStart)
            return .rejectedStale(stale: stale, requeued: replacements)
        case .rejectedCancelled:
            requeue(group, graph: graph, epochAtStart: epochAtStart)
            return .cancelled
        case .rejectedPersistence(let message):
            return .persistenceFailed(message)
        }
    }

    // MARK: Internals

    @discardableResult
    private func enqueueLocked(_ node: MetricNodeID, priority: MetricPriority, force: Bool) -> MetricRequestDisposition {
        if var existing = pending[node] {
            let upgraded = priority < existing.priority
            if upgraded { existing.priority = priority }
            existing.force = existing.force || force
            pending[node] = existing
            counters.coalescedCount += 1
            return upgraded ? .upgraded : .coalesced
        }
        sequence += 1
        pending[node] = Pending(priority: priority, sequence: sequence, force: force)
        return .queued
    }

    private func requeue(_ nodes: Set<MetricNodeID>, graph: MetricDependencyGraph, epochAtStart: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard epoch == epochAtStart else { return }
        for node in nodes {
            enqueueLocked(node, priority: MetricPriority.classify(node, graph: graph), force: false)
        }
    }

    private func isReusable(_ node: MetricNodeID) -> Bool {
        guard let result = gate.published(node), !result.provenance.isProvisional,
              let snapshot = gate.capture(node, inputPayloadDigest: payloadDigest?(node)) else {
            return false
        }
        return result.provenance.snapshotFingerprint == snapshot.fingerprint
    }

    private func popNext(limit: MetricPriority,
                         graph: MetricDependencyGraph) -> (node: MetricNodeID, priority: MetricPriority, force: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        var best: (node: MetricNodeID, entry: Pending)?
        for (node, entry) in pending where entry.priority <= limit {
            guard let current = best else {
                best = (node, entry)
                continue
            }
            if Self.precedes(node, entry, current.node, current.entry, graph) { best = (node, entry) }
        }
        guard let chosen = best else { return nil }
        pending.removeValue(forKey: chosen.node)
        return (chosen.node, chosen.entry.priority, chosen.entry.force)
    }

    /// Priority class first, then dependencies before dependents, then oldest
    /// day, then request order.
    private static func precedes(_ lhs: MetricNodeID, _ lhsEntry: Pending,
                                 _ rhs: MetricNodeID, _ rhsEntry: Pending,
                                 _ graph: MetricDependencyGraph) -> Bool {
        let left = (lhsEntry.priority.rawValue, lhs.kind.rank, graph.dayIndex(of: lhs.dayKey), lhsEntry.sequence)
        let right = (rhsEntry.priority.rawValue, rhs.kind.rank, graph.dayIndex(of: rhs.dayKey), rhsEntry.sequence)
        return left < right
    }

    private func makeContext(token: MetricCancellationToken,
                             provisional: [MetricNodeID: MetricOutcome]) -> MetricComputeContext {
        let gate = self.gate
        return MetricComputeContext(token: token, provisional: provisional,
                                    lookup: { gate.published($0)?.outcome })
    }

    private func execute(_ node: MetricNodeID, priority: MetricPriority, force: Bool) -> MetricRunOutcome {
        lock.lock()
        let epochAtStart = epoch
        let pendingNow = Set(pending.keys).union(inFlight.keys)
        lock.unlock()

        guard let snapshot = gate.capture(node, inputPayloadDigest: payloadDigest?(node),
                                          pendingUpstream: pendingNow) else {
            return .failed(node, "unknown node")
        }
        if !force, let existing = gate.published(node), !existing.provenance.isProvisional,
           existing.provenance.snapshotFingerprint == snapshot.fingerprint {
            lock.lock()
            counters.reuseCount += 1
            lock.unlock()
            return .reused(node)
        }

        let token = MetricCancellationToken()
        lock.lock()
        inFlight[node] = InFlight(snapshot: snapshot, token: token)
        lock.unlock()
        defer {
            lock.lock()
            inFlight.removeValue(forKey: node)
            lock.unlock()
        }

        let computation: MetricComputation
        if let memoized = memoLookup(snapshot.fingerprint) {
            computation = memoized
        } else {
            lock.lock()
            counters.computeCount += 1
            lock.unlock()
            let context = makeContext(token: token, provisional: [:])
            do {
                computation = try compute(snapshot, context)
            } catch is MetricCancelled {
                return cancelled(node, priority: priority, epochAtStart: epochAtStart)
            } catch {
                return .failed(node, String(describing: error))
            }
            memoStore(snapshot.fingerprint, computation)
        }

        if token.isCancelled { return cancelled(node, priority: priority, epochAtStart: epochAtStart) }
        switch gate.publish([MetricGroupItem(snapshot: snapshot, computation: computation)], token: token) {
        case .published(_, let changed):
            lock.lock()
            counters.publishedCount += 1
            lock.unlock()
            scheduleDigestDependents(of: node)
            return .published(node: node, changedOutput: !changed.isEmpty)
        case .rejectedStale:
            lock.lock()
            counters.staleRejections += 1
            if epoch == epochAtStart { enqueueLocked(node, priority: priority, force: false) }
            lock.unlock()
            return .rejectedStale(node)
        case .rejectedCancelled:
            return cancelled(node, priority: priority, epochAtStart: epochAtStart)
        case .rejectedPersistence(let message):
            return .persistenceFailed(node, message)
        }
    }

    private func cancelled(_ node: MetricNodeID, priority: MetricPriority, epochAtStart: Int) -> MetricRunOutcome {
        lock.lock()
        if epoch == epochAtStart { enqueueLocked(node, priority: priority, force: false) }
        lock.unlock()
        return .cancelled(node)
    }

    /// After a node's output changed, direct dependents that were computed
    /// against its previous output are queued.
    private func scheduleDigestDependents(of node: MetricNodeID) {
        let graph = gate.currentGraph()
        let newDigest = gate.published(node)?.provenance.outputDigest
        for child in graph.downstream(of: node) {
            guard let childResult = gate.published(child) else { continue }
            let captured = childResult.provenance.upstream.first(where: { $0.node == node })?.digest
            if captured != newDigest {
                lock.lock()
                enqueueLocked(child, priority: MetricPriority.classify(child, graph: graph), force: false)
                lock.unlock()
            }
        }
    }

    private func memoLookup(_ key: String) -> MetricComputation? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = memo[key] else { return nil }
        counters.memoHits += 1
        return value
    }

    private func memoStore(_ key: String, _ value: MetricComputation) {
        lock.lock()
        defer { lock.unlock() }
        if memo[key] == nil { memoOrder.append(key) }
        memo[key] = value
        while memoOrder.count > memoLimit {
            let oldest = memoOrder.removeFirst()
            memo.removeValue(forKey: oldest)
        }
    }
}

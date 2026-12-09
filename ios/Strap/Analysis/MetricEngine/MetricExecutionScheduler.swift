import Foundation

/// Lower raw value runs first. Current-night Sleep/Recovery never waits for
/// historical reconciliation: priority is not blocked by dependencies, a
/// current result built on still-pending history is flagged provisional and is
/// settled (or replaced) as soon as that history publishes.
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

/// What a calculation may read: the cancellation token, the frozen leaf payload
/// and the frozen upstream values captured in its snapshot. There is no live
/// lookup, so every value consumed is covered by the snapshot's stamps.
struct MetricComputeContext {
    let token: MetricCancellationToken
    /// The frozen leaf input of the node being computed (nil: none recorded).
    let leafInput: MetricLeafPayload?
    private let frozen: [MetricNodeID: MetricOutcome]

    init(token: MetricCancellationToken, leafInput: MetricLeafPayload?, frozen: [MetricNodeID: MetricOutcome]) {
        self.token = token
        self.leafInput = leafInput
        self.frozen = frozen
    }

    /// `nil`: the upstream node had no published result when the snapshot was captured.
    func upstreamOutcome(_ node: MetricNodeID) -> MetricOutcome? {
        frozen[node]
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
    /// Another live execution owns the node. The work stays queued.
    case deferred(MetricNodeID)

    var node: MetricNodeID {
        switch self {
        case .published(let node, _): return node
        case .reused(let node), .rejectedStale(let node), .cancelled(let node), .deferred(let node): return node
        case .failed(let node, _), .persistenceFailed(let node, _): return node
        }
    }
}

enum MetricGroupRunOutcome: Equatable, Sendable {
    case published(generation: Int, changedNodes: [MetricNodeID])
    case rejectedStale(stale: Set<MetricNodeID>, requeued: Set<MetricNodeID>)
    case cancelled
    case failed(MetricNodeID, String)
    /// Durable persistence failed; nothing was committed and every member is requeued.
    case persistenceFailed(String)
    /// A member is owned by another live execution; nothing ran and the members are requeued.
    case deferred(Set<MetricNodeID>)
}

struct MetricApplyOutcome: Equatable, Sendable {
    let affected: Set<MetricNodeID>
    /// Non-nil when the change could not be made durable and was NOT recorded.
    let persistenceError: String?
    /// Non-nil when the input was refused without being recorded (for example an unknown node).
    var rejection: String? = nil
}

struct MetricSchedulerStats: Equatable, Sendable {
    var computeCount = 0
    var reuseCount = 0
    var memoHits = 0
    var coalescedCount = 0
    var staleRejections = 0
    var cancellations = 0
    var publishedCount = 0
    var persistenceFailures = 0
    var deferrals = 0
}

/// Dependency-aware incremental executor over `MetricPublicationGate`.
///
/// - Leaf inputs are recorded through `applyLeafInput`; every recorded mutation
///   gets a fresh revision and enqueues the affected nodes.
/// - Duplicate requests coalesce; valid results (same snapshot fingerprint) are reused.
/// - Stale or cancelled work is rejected by the gate and only that node is requeued.
/// - Every running execution owns its nodes through a unique owner id. A live
///   owner is never overwritten; a cancelled owner may be superseded; cleanup
///   removes only the state its own execution created.
/// - Failed persistence requeues the work instead of dropping it.
///
/// Work is driven by `runNext` / `drain` so it is deterministic. Compute runs
/// without any lock held, so a mutation may arrive mid-calculation.
final class MetricExecutionScheduler: @unchecked Sendable {
    typealias Compute = (MetricSnapshot, MetricComputeContext) throws -> MetricComputation

    private struct Pending {
        var priority: MetricPriority
        var sequence: Int
        var force: Bool
    }

    private struct InFlight {
        let owner: UInt64
        var snapshot: MetricSnapshot?
        let token: MetricCancellationToken
    }

    private let gate: MetricPublicationGate
    private let compute: Compute
    private let memoLimit: Int
    private let lock = NSLock()
    private var pending: [MetricNodeID: Pending] = [:]
    private var inFlight: [MetricNodeID: InFlight] = [:]
    private var nextOwner: UInt64 = 0
    private var sequence = 0
    private var epoch = 0
    private var memo: [String: MetricComputation] = [:]
    private var memoOrder: [String] = []
    private var counters = MetricSchedulerStats()

    init(gate: MetricPublicationGate,
         memoLimit: Int = 256,
         compute: @escaping Compute) {
        self.gate = gate
        self.memoLimit = max(8, memoLimit)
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
        if let flight = inFlight[node], !flight.token.isCancelled {
            let stale = flight.snapshot.map { !gate.staleness(of: $0).isEmpty } ?? false
            if !stale && !force {
                counters.coalescedCount += 1
                return .coalesced
            }
            cancelLocked(flight.token)
            enqueueLocked(node, priority: resolved, force: force)
            return .rerunAfterInFlight
        }
        return enqueueLocked(node, priority: resolved, force: force)
    }

    /// Commits a new leaf payload and enqueues the node (if it has a result or is
    /// already queued or running) and everything downstream of it. Live executions
    /// on those nodes are cancelled; they can no longer publish.
    @discardableResult
    func applyLeafInput(_ node: MetricNodeID, payload: MetricLeafPayload) -> MetricApplyOutcome {
        let effect = gate.applyLeafInput(node, payload: payload)
        if let error = effect.persistenceError {
            lock.lock()
            counters.persistenceFailures += 1
            lock.unlock()
            return MetricApplyOutcome(affected: [], persistenceError: error)
        }
        if let rejection = effect.rejection {
            return MetricApplyOutcome(affected: [], persistenceError: nil, rejection: rejection)
        }
        return enqueueAffected(effect.affected)
    }

    /// Records an input change, cancels affected in-flight work and enqueues
    /// replacement computation only for affected nodes that already have
    /// results (or are queued / running). If the change cannot be made durable
    /// it is not recorded and `persistenceError` is set; the caller must retry.
    @discardableResult
    func applyChecked(_ mutation: (inout MetricRevisionLedger) -> MetricChange?) -> MetricApplyOutcome {
        let effect = gate.apply(mutation)
        if let error = effect.persistenceError {
            lock.lock()
            counters.persistenceFailures += 1
            lock.unlock()
            return MetricApplyOutcome(affected: [], persistenceError: error)
        }
        guard effect.change != nil else { return MetricApplyOutcome(affected: [], persistenceError: nil) }
        return enqueueAffected(effect.affected)
    }

    /// Convenience over `applyChecked` that returns the affected nodes.
    @discardableResult
    func apply(_ mutation: (inout MetricRevisionLedger) -> MetricChange?) -> Set<MetricNodeID> {
        applyChecked(mutation).affected
    }

    private func enqueueAffected(_ affected: Set<MetricNodeID>) -> MetricApplyOutcome {
        let graph = gate.currentGraph()
        lock.lock()
        defer { lock.unlock() }
        for node in affected {
            let running = inFlight[node]
            if let running { cancelLocked(running.token) }
            if pending[node] != nil || running != nil || gate.published(node) != nil {
                enqueueLocked(node, priority: MetricPriority.classify(node, graph: graph), force: false)
            }
        }
        return MetricApplyOutcome(affected: affected, persistenceError: nil)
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
        for flight in inFlight.values { cancelLocked(flight.token) }
        lock.unlock()
    }

    // MARK: Execution

    @discardableResult
    func runNext(upTo limit: MetricPriority = .historical) -> MetricRunOutcome? {
        let graph = gate.currentGraph()
        guard let job = popNext(limit: limit, graph: graph) else { return nil }
        return execute(job.node, priority: job.priority, force: job.force)
    }

    /// Runs queued work until none is runnable. Stops early (work stays queued)
    /// on a persistence failure or a deferral, so a failing store or a busy node
    /// cannot spin the loop.
    @discardableResult
    func drain(maxJobs: Int = 10_000, upTo limit: MetricPriority = .historical) -> [MetricRunOutcome] {
        var outcomes: [MetricRunOutcome] = []
        var remaining = max(0, maxJobs)
        while remaining > 0, let outcome = runNext(upTo: limit) {
            outcomes.append(outcome)
            remaining -= 1
            switch outcome {
            case .persistenceFailed, .deferred: return outcomes
            default: break
            }
        }
        return outcomes
    }

    /// Computes related nodes in dependency order and publishes them in one
    /// atomic commit (for example the current night's Sleep and Recovery).
    /// Every member, reused ones included, is validated against the complete
    /// causal vector. If any member is stale, nothing is committed; only the stale
    /// members and their in-group dependents are requeued. `force` bypasses reuse and the memo.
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
        let pendingOutside = Set(pending.keys).union(inFlight.keys).subtracting(group)
        guard let owner = claimLocked(ordered, snapshot: nil, token: token) else {
            counters.deferrals += 1
            for node in ordered {
                enqueueLocked(node, priority: MetricPriority.classify(node, graph: graph), force: force)
            }
            lock.unlock()
            return .deferred(group)
        }
        for node in ordered { pending.removeValue(forKey: node) }
        lock.unlock()
        defer {
            lock.lock()
            releaseLocked(owner, ordered)
            lock.unlock()
        }

        var items: [MetricGroupItem] = []
        var stamps: [MetricUpstreamStamp] = []
        var groupDigests: [MetricNodeID: String] = [:]
        for node in ordered {
            guard let snapshot = gate.capture(node, provisionalUpstream: stamps,
                                              pendingUpstream: pendingOutside) else {
                return .failed(node, "unknown node")
            }
            let computation: MetricComputation
            var reused = false
            if !force, canReuse(snapshot) {
                let existing = gate.published(node)
                computation = MetricComputation(outcome: existing?.outcome ?? .missing(.noInput),
                                                payloadDigest: existing?.provenance.payloadDigest)
                reused = true
                lock.lock()
                counters.reuseCount += 1
                lock.unlock()
            } else if !force, let memoized = memoLookup(snapshot.fingerprint) {
                computation = memoized
            } else {
                lock.lock()
                counters.computeCount += 1
                lock.unlock()
                do {
                    computation = try compute(snapshot, makeContext(token: token, snapshot: snapshot))
                } catch is MetricCancelled {
                    requeue(group, graph: graph, epochAtStart: epochAtStart, force: force)
                    return .cancelled
                } catch {
                    return .failed(node, String(describing: error))
                }
                if computation.hasNonFiniteValue { return .failed(node, "non-finite metric value") }
                // Only results computed against unchanged inputs may be cached.
                if inputsConsistent(snapshot, token: token, groupDigests: groupDigests) {
                    memoStore(snapshot.fingerprint, computation)
                }
            }
            // Same-group dependents see this member as provisional or settled, mirroring
            // what its published result will report.
            stamps.append(MetricUpstreamStamp(node: node, digest: computation.outputDigest,
                                              outcome: computation.outcome,
                                              state: snapshot.isProvisional ? .provisional : .settled,
                                              required: true))
            groupDigests[node] = computation.outputDigest
            items.append(MetricGroupItem(snapshot: snapshot, computation: computation, isReused: reused))
        }

        if token.isCancelled {
            requeue(group, graph: graph, epochAtStart: epochAtStart, force: force)
            return .cancelled
        }
        // Superseded owners cannot publish. Supersession always cancels the token first.
        lock.lock()
        let owned = ordered.allSatisfy { inFlight[$0]?.owner == owner }
        lock.unlock()
        guard owned else {
            requeue(group, graph: graph, epochAtStart: epochAtStart, force: force)
            return .cancelled
        }

        switch gate.publish(items, token: token) {
        case .published(let generation, let changed):
            lock.lock()
            counters.publishedCount += items.filter { !$0.isReused }.count
            lock.unlock()
            for node in changed { scheduleDigestDependents(of: node) }
            return .published(generation: generation, changedNodes: changed)
        case .rejectedStale(let reasons):
            let stale = Set(reasons.keys)
            let replacements = graph.downstreamClosure(of: stale).intersection(group)
            lock.lock()
            counters.staleRejections += stale.count
            lock.unlock()
            requeue(replacements, graph: graph, epochAtStart: epochAtStart, force: force)
            return .rejectedStale(stale: stale, requeued: replacements)
        case .rejectedCancelled:
            requeue(group, graph: graph, epochAtStart: epochAtStart, force: force)
            return .cancelled
        case .rejectedPersistence(let message):
            lock.lock()
            counters.persistenceFailures += 1
            lock.unlock()
            requeue(group, graph: graph, epochAtStart: epochAtStart, force: force)
            return .persistenceFailed(message)
        case .rejectedInvalid(let reasons):
            let node = reasons.keys.sorted { $0.description < $1.description }.first ?? ordered[0]
            return .failed(node, "invalid publication: \(reasons)")
        }
    }

    // MARK: Ownership

    /// All-or-nothing claim. A node owned by a live (not cancelled) execution
    /// cannot be claimed; a node owned by a cancelled execution is superseded.
    private func claimLocked(_ nodes: [MetricNodeID],
                             snapshot: MetricSnapshot?,
                             token: MetricCancellationToken) -> UInt64? {
        for node in nodes {
            if let existing = inFlight[node], !existing.token.isCancelled { return nil }
        }
        nextOwner += 1
        let owner = nextOwner
        for node in nodes {
            inFlight[node] = InFlight(owner: owner, snapshot: snapshot, token: token)
        }
        return owner
    }

    /// Removes only entries still owned by `owner`, so an older execution can
    /// never remove a newer execution's state.
    private func releaseLocked(_ owner: UInt64, _ nodes: [MetricNodeID]) {
        for node in nodes where inFlight[node]?.owner == owner {
            inFlight.removeValue(forKey: node)
        }
    }

    private func cancelLocked(_ token: MetricCancellationToken) {
        let already = token.isCancelled
        if token.cancel(), !already { counters.cancellations += 1 }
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

    private func requeue(_ nodes: Set<MetricNodeID>, graph: MetricDependencyGraph,
                         epochAtStart: Int, force: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard epoch == epochAtStart else { return }
        for node in nodes {
            enqueueLocked(node, priority: MetricPriority.classify(node, graph: graph), force: force)
        }
    }

    /// Reuse needs a snapshot whose dependencies are all settled and an existing,
    /// canonical result built from identical causal inputs (same fingerprint).
    private func canReuse(_ snapshot: MetricSnapshot) -> Bool {
        guard !snapshot.isProvisional,
              let existing = gate.published(snapshot.node),
              !existing.provenance.isProvisional else { return false }
        return existing.provenance.snapshotFingerprint == snapshot.fingerprint
    }

    private func isReusable(_ node: MetricNodeID) -> Bool {
        lock.lock()
        let pendingNow = Set(pending.keys).union(inFlight.keys)
        lock.unlock()
        guard let snapshot = gate.capture(node, pendingUpstream: pendingNow) else {
            return false
        }
        return canReuse(snapshot)
    }

    private func popNext(limit: MetricPriority,
                         graph: MetricDependencyGraph) -> (node: MetricNodeID, priority: MetricPriority, force: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        var best: (node: MetricNodeID, entry: Pending)?
        for (node, entry) in pending where entry.priority <= limit {
            if let flight = inFlight[node], !flight.token.isCancelled { continue }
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

    private func makeContext(token: MetricCancellationToken, snapshot: MetricSnapshot) -> MetricComputeContext {
        MetricComputeContext(token: token, leafInput: snapshot.leafPayload,
                             frozen: snapshot.frozenUpstreamOutcomes)
    }

    private func execute(_ node: MetricNodeID, priority: MetricPriority, force: Bool) -> MetricRunOutcome {
        lock.lock()
        let epochAtStart = epoch
        let pendingNow = Set(pending.keys).union(inFlight.keys)
        lock.unlock()

        guard let snapshot = gate.capture(node, pendingUpstream: pendingNow) else {
            return .failed(node, "unknown node")
        }
        if !force, canReuse(snapshot) {
            lock.lock()
            counters.reuseCount += 1
            lock.unlock()
            // Reuse publishes nothing, so settle dependents that were waiting on this node.
            gate.settle()
            return .reused(node)
        }

        let token = MetricCancellationToken()
        lock.lock()
        guard let owner = claimLocked([node], snapshot: snapshot, token: token) else {
            counters.deferrals += 1
            enqueueLocked(node, priority: priority, force: force)
            lock.unlock()
            return .deferred(node)
        }
        lock.unlock()
        defer {
            lock.lock()
            releaseLocked(owner, [node])
            lock.unlock()
        }

        let computation: MetricComputation
        if !force, let memoized = memoLookup(snapshot.fingerprint) {
            computation = memoized
        } else {
            lock.lock()
            counters.computeCount += 1
            lock.unlock()
            do {
                computation = try compute(snapshot, makeContext(token: token, snapshot: snapshot))
            } catch is MetricCancelled {
                return cancelled(node, priority: priority, force: force, epochAtStart: epochAtStart)
            } catch {
                return .failed(node, String(describing: error))
            }
            if computation.hasNonFiniteValue { return .failed(node, "non-finite metric value") }
            if inputsConsistent(snapshot, token: token, groupDigests: [:]) {
                memoStore(snapshot.fingerprint, computation)
            }
        }

        // A computation whose owner was superseded or cancelled never publishes.
        lock.lock()
        let owned = inFlight[node]?.owner == owner
        lock.unlock()
        if token.isCancelled || !owned {
            return cancelled(node, priority: priority, force: force, epochAtStart: epochAtStart)
        }
        switch gate.publish([MetricGroupItem(snapshot: snapshot, computation: computation)], token: token) {
        case .published(_, let changed):
            lock.lock()
            counters.publishedCount += 1
            lock.unlock()
            scheduleDigestDependents(of: node)
            return .published(node: node, changedOutput: !changed.isEmpty)
        case .rejectedStale:
            return staleRejection(node, priority: priority, force: force, epochAtStart: epochAtStart)
        case .rejectedCancelled:
            return cancelled(node, priority: priority, force: force, epochAtStart: epochAtStart)
        case .rejectedPersistence(let message):
            lock.lock()
            counters.persistenceFailures += 1
            if epoch == epochAtStart { enqueueLocked(node, priority: priority, force: force) }
            lock.unlock()
            return .persistenceFailed(node, message)
        case .rejectedInvalid(let reasons):
            return .failed(node, "invalid publication: \(reasons)")
        }
    }

    private func staleRejection(_ node: MetricNodeID, priority: MetricPriority,
                                force: Bool, epochAtStart: Int) -> MetricRunOutcome {
        lock.lock()
        counters.staleRejections += 1
        if epoch == epochAtStart { enqueueLocked(node, priority: priority, force: force) }
        lock.unlock()
        return .rejectedStale(node)
    }

    private func cancelled(_ node: MetricNodeID, priority: MetricPriority,
                           force: Bool, epochAtStart: Int) -> MetricRunOutcome {
        lock.lock()
        if epoch == epochAtStart { enqueueLocked(node, priority: priority, force: force) }
        lock.unlock()
        return .cancelled(node)
    }

    /// A computation may be cached only if nothing it depends on moved while it
    /// ran: not cancelled, and the snapshot's causal vector still current.
    private func inputsConsistent(_ snapshot: MetricSnapshot,
                                  token: MetricCancellationToken,
                                  groupDigests: [MetricNodeID: String]) -> Bool {
        if token.isCancelled { return false }
        return gate.staleness(of: snapshot, assumingGroup: groupDigests).isEmpty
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

import Foundation

/// Cooperative cancellation with an explicit commit point.
///
/// States: `active` -> `cancelled`, or `active` -> `committing` -> `committed`.
/// The publication gate moves a token to `committing` under its own lock
/// *before* it persists and publishes, so `cancel()` has a precise meaning:
///
/// - returns `true`: the execution can no longer publish;
/// - returns `false`: publication already started or finished (it linearises
///   before the cancellation). If durable persistence then fails, a cancel that
///   arrived during the commit is honoured (the token ends `cancelled`).
final class MetricCancellationToken: @unchecked Sendable {
    private enum State { case active, committing, cancelled, committed }

    private let lock = NSLock()
    private var state: State = .active
    private var cancelRequestedDuringCommit = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state == .cancelled
    }

    @discardableResult
    func cancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .active:
            state = .cancelled
            return true
        case .cancelled:
            return true
        case .committing:
            cancelRequestedDuringCommit = true
            return false
        case .committed:
            return false
        }
    }

    /// Publication gate only. `false`: the token was already cancelled.
    func beginCommit() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state == .active else { return false }
        state = .committing
        return true
    }

    /// Publication gate only.
    func finishCommit() {
        lock.lock()
        state = .committed
        lock.unlock()
    }

    /// Publication gate only: persistence failed, nothing was committed.
    func abortCommit() {
        lock.lock()
        if state == .committing {
            state = cancelRequestedDuringCommit ? .cancelled : .active
        }
        lock.unlock()
    }
}

struct MetricCancelled: Error {}

enum MetricStaleReason: Hashable, Sendable {
    case unknownNode
    case inputRangeChanged
    /// The node's upstream set, required flags or revision components no longer
    /// match the dependency graph the snapshot was built from.
    case dependencySpecChanged
    case componentChanged(MetricRevisionComponent, captured: Int, current: Int)
    /// The node's own leaf input was committed again since capture. Any new
    /// mutation changes the revision, even when the payload returns to an earlier value.
    case leafChanged(captured: MetricLeafStamp, current: MetricLeafStamp)
    case upstreamChanged(MetricNodeID)
    /// A reused group member is no longer the published result it was captured against,
    /// or was captured while its own dependencies were unsettled.
    case reusedResultChanged
}

/// Structural defects that make a group unpublishable regardless of freshness.
enum MetricInvalidReason: Hashable, Sendable {
    case duplicateIdentity
    case nonFiniteValue
}

struct MetricGroupItem: Sendable {
    let snapshot: MetricSnapshot
    let computation: MetricComputation
    /// `true` when `computation` is the already-published result being reused as a
    /// member of the group. Reused members are validated like any other member.
    let isReused: Bool

    init(snapshot: MetricSnapshot, computation: MetricComputation, isReused: Bool = false) {
        self.snapshot = snapshot
        self.computation = computation
        self.isReused = isReused
    }
}

enum MetricPublishOutcome: Equatable, Sendable {
    /// `changedNodes` are the nodes whose output digest actually changed.
    case published(generation: Int, changedNodes: [MetricNodeID])
    case rejectedStale([MetricNodeID: [MetricStaleReason]])
    case rejectedCancelled([MetricNodeID])
    case rejectedPersistence(String)
    case rejectedInvalid([MetricNodeID: MetricInvalidReason])
}

enum MetricFreshness: Equatable, Sendable {
    case missing
    case current
    case stale([MetricStaleReason])
}

struct MetricChangeEffect: Equatable, Sendable {
    let change: MetricChange?
    let affected: Set<MetricNodeID>
    /// Non-nil when the change could not be made durable. It is NOT recorded and the caller must retry.
    let persistenceError: String?
    /// Non-nil when the input was refused without being recorded (for example an unknown node).
    let rejection: String?

    init(change: MetricChange?, affected: Set<MetricNodeID>,
         persistenceError: String? = nil, rejection: String? = nil) {
        self.change = change
        self.affected = affected
        self.persistenceError = persistenceError
        self.rejection = rejection
    }
}

/// One consistent generation of published results. Home, history and detail
/// screens read the same view, so they cannot disagree.
struct MetricPublishedView: Sendable {
    let generation: Int
    let results: [MetricNodeID: MetricPublishedResult]

    func outcome(_ node: MetricNodeID) -> MetricOutcome? { results[node]?.outcome }
}

struct MetricPersistenceUnsupported: Error {}

/// Durable sink invoked inside the commit, with the gate lock held.
///
/// Transactional contract (every conforming store must honour it):
/// 1. `persist(results:ledger:)` is atomic and durable: either every result and
///    the ledger are stored in one transaction, or nothing is. It must throw on
///    any partial failure and must leave previously stored state untouched.
/// 2. `persistLedger(_:)` is atomic and durable for the ledger alone, including
///    its leaf records and lineage epoch. It is called for every input change
///    *before* the change becomes visible.
/// 3. The stored ledger is always at least as new as every stored result's
///    captured revisions (the gate guarantees the call order).
/// 4. Implementations must not call back into the gate or scheduler.
/// 5. A throw means "not stored". The gate then commits nothing and the
///    scheduler requeues the work; it is never dropped.
/// 6. Reload only through `MetricPublicationGate.restore`, which verifies the
///    ledger and every provenance record before trusting them.
protocol MetricPublicationPersistence: AnyObject {
    func persist(results: [MetricPublishedResult], ledger: MetricRevisionLedger) throws
    func persistLedger(_ ledger: MetricRevisionLedger) throws
}

extension MetricPublicationPersistence {
    /// Fail closed: a sink that does not implement durable ledger persistence
    /// cannot accept input changes, rather than silently losing them.
    func persistLedger(_ ledger: MetricRevisionLedger) throws {
        throw MetricPersistenceUnsupported()
    }
}

enum MetricRestoreError: Error, Equatable {
    case invalidLedger(String)
}

/// A verified restore. `rejected` lists restored results that failed
/// verification and were NOT loaded; the caller must recompute those nodes.
struct MetricRestoreResult {
    let gate: MetricPublicationGate
    let rejected: [MetricNodeID: String]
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

    /// Deterministic test seam. Runs under the gate lock after validation and
    /// immediately before the commit point. It must not call back into the gate.
    var publicationBoundaryHook: (() -> Void)?

    init(graph: MetricDependencyGraph,
         ledger: MetricRevisionLedger = MetricRevisionLedger(),
         persistence: MetricPublicationPersistence? = nil,
         clock: @escaping () -> Int = { Int(Date().timeIntervalSince1970) }) {
        self.graph = graph
        self.ledger = ledger
        self.results = [:]
        self.generation = 0
        self.persistence = persistence
        self.clock = clock
    }

    private init(graph: MetricDependencyGraph,
                 ledger: MetricRevisionLedger,
                 verifiedResults: [MetricNodeID: MetricPublishedResult],
                 generation: Int,
                 persistence: MetricPublicationPersistence?,
                 clock: @escaping () -> Int) {
        self.graph = graph
        self.ledger = ledger
        self.results = verifiedResults
        self.generation = generation
        self.persistence = persistence
        self.clock = clock
    }

    // MARK: Verified restore

    /// Rebuilds a gate from durable state. A ledger that fails verification aborts
    /// the restore. Each result is verified individually: self-consistency, no
    /// duplicate identity, same lineage epoch, and never ahead of the restored
    /// ledger (a result that captured a revision the ledger has not reached means
    /// the ledger was rolled back).
    static func restore(graph: MetricDependencyGraph,
                        ledger: MetricRevisionLedger,
                        results: [MetricPublishedResult],
                        persistence: MetricPublicationPersistence? = nil,
                        clock: @escaping () -> Int = { Int(Date().timeIntervalSince1970) }) throws -> MetricRestoreResult {
        if let problem = ledger.integrityProblem() { throw MetricRestoreError.invalidLedger(problem) }

        var counts: [MetricNodeID: Int] = [:]
        for result in results { counts[result.node, default: 0] += 1 }

        var accepted: [MetricNodeID: MetricPublishedResult] = [:]
        var rejected: [MetricNodeID: String] = [:]
        for result in results {
            let node = result.node
            if (counts[node] ?? 0) > 1 {
                rejected[node] = "duplicate restored identity"
                continue
            }
            if let problem = result.integrityProblem() {
                rejected[node] = problem
                continue
            }
            let stored = result.provenance
            if stored.leaf.epoch != ledger.epoch {
                rejected[node] = "leaf epoch differs from the restored ledger"
                continue
            }
            let currentLeaf = ledger.leafStamp(for: node)
            if stored.leaf.revision > currentLeaf.revision {
                rejected[node] = "leaf revision is ahead of the restored ledger"
                continue
            }
            if stored.leaf.revision == currentLeaf.revision && stored.leaf.digest != currentLeaf.digest {
                rejected[node] = "leaf payload conflicts with the restored ledger"
                continue
            }
            if MetricRevisionComponent.allCases.contains(where: { stored.capturedVector[$0] > ledger.vector[$0] }) {
                rejected[node] = "captured revision is ahead of the restored ledger"
                continue
            }
            let ahead = stored.effectiveRevisions.contains { entry in
                ledger.effectiveRevision(entry.component, over: stored.inputRange,
                                         ownerDayKey: node.dayKey) < entry.revision
            }
            if ahead {
                rejected[node] = "effective revision is ahead of the restored ledger"
                continue
            }
            accepted[node] = result
        }
        let restoredGeneration = accepted.values.map { $0.provenance.publicationGeneration }.max() ?? 0
        let gate = MetricPublicationGate(graph: graph, ledger: ledger, verifiedResults: accepted,
                                         generation: restoredGeneration, persistence: persistence, clock: clock)
        return MetricRestoreResult(gate: gate, rejected: rejected)
    }

    // MARK: Inputs

    /// Records an input change atomically with respect to publication. The change
    /// is made durable first; if that fails the ledger is left untouched.
    @discardableResult
    func apply(_ mutation: (inout MetricRevisionLedger) -> MetricChange?) -> MetricChangeEffect {
        lock.lock()
        defer { lock.unlock() }
        var working = ledger
        guard let change = mutation(&working) else {
            return MetricChangeEffect(change: nil, affected: [])
        }
        working.compact()
        do {
            try persistence?.persistLedger(working)
        } catch {
            return MetricChangeEffect(change: nil, affected: [], persistenceError: String(describing: error))
        }
        ledger = working
        return MetricChangeEffect(change: change, affected: graph.affectedNodes(by: change))
    }

    /// Commits a new leaf payload for `node` as its own mutation with a new revision.
    /// Durable before visible, exactly like `apply`.
    @discardableResult
    func applyLeafInput(_ node: MetricNodeID, payload: MetricLeafPayload) -> MetricChangeEffect {
        lock.lock()
        defer { lock.unlock() }
        guard graph.spec(for: node) != nil else {
            return MetricChangeEffect(change: nil, affected: [], rejection: "unknown node \(node)")
        }
        var working = ledger
        working.recordLeafInput(node, payload: payload)
        do {
            try persistence?.persistLedger(working)
        } catch {
            return MetricChangeEffect(change: nil, affected: [], persistenceError: String(describing: error))
        }
        ledger = working
        return MetricChangeEffect(change: nil, affected: graph.downstreamClosure(of: [node]))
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
        let reasons = reasonsLocked(result, view: results, group: [:])
        return reasons.isEmpty ? .current : .stale(reasons)
    }

    /// A result is canonical when it is published, not provisional, fresh, and
    /// every dependency it consumed is settled (or not applicable). A missing
    /// required dependency is never canonical.
    func isCanonical(_ node: MetricNodeID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var memo: [MetricNodeID: Bool] = [:]
        return canonicalLocked(node, view: results, memo: &memo)
    }

    // MARK: Capture

    /// Captures a node's exact inputs: its leaf payload with stamp, and every
    /// upstream dependency with its frozen value and dependency state.
    /// `provisionalUpstream` supplies states for same-group members not yet
    /// published; `pendingUpstream` marks upstream work still queued or running.
    func capture(_ node: MetricNodeID,
                 provisionalUpstream: [MetricUpstreamStamp] = [],
                 pendingUpstream: Set<MetricNodeID> = []) -> MetricSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let spec = graph.spec(for: node) else { return nil }
        var memo: [MetricNodeID: Bool] = [:]
        var stamps: [MetricUpstreamStamp] = []
        for up in spec.upstream {
            let required = spec.isRequired(up)
            if let override = provisionalUpstream.first(where: { $0.node == up }) {
                stamps.append(MetricUpstreamStamp(node: up, digest: override.digest, outcome: override.outcome,
                                                  state: override.state, required: required))
                continue
            }
            let state = dependencyStateLocked(up, required: required,
                                              pending: pendingUpstream.contains(up),
                                              view: results, memo: &memo)
            let result = results[up]
            stamps.append(MetricUpstreamStamp(node: up, digest: result?.provenance.outputDigest,
                                              outcome: result?.outcome, state: state, required: required))
        }
        return MetricSnapshot.make(spec: spec, ledger: ledger, upstream: stamps)
    }

    /// `assumingGroup` supplies the output digests of same-group members that
    /// are computed but not yet published.
    func staleness(of snapshot: MetricSnapshot,
                   assumingGroup group: [MetricNodeID: String] = [:]) -> [MetricStaleReason] {
        lock.lock()
        defer { lock.unlock() }
        return staleness(node: snapshot.node, inputRange: snapshot.inputRange,
                         effective: snapshot.effectiveEntries, leaf: snapshot.leaf,
                         upstream: snapshot.upstream, view: results, group: group)
    }

    // MARK: Publish

    /// Atomic group commit. Every member (reused ones included) is validated against
    /// the complete causal vector under the commit lock. If any member is stale,
    /// invalid, or the token is cancelled, nothing is committed. On success the same
    /// commit settles any provisional result whose dependencies are now settled,
    /// even when output is unchanged. Results are durable before they are visible.
    func publish(_ items: [MetricGroupItem], token: MetricCancellationToken? = nil) -> MetricPublishOutcome {
        lock.lock()
        defer { lock.unlock() }
        if items.isEmpty { return .published(generation: generation, changedNodes: []) }
        let nodes = items.map { $0.snapshot.node }
        if token?.isCancelled == true { return .rejectedCancelled(nodes) }

        // Structural validity: unique identities, finite values.
        var seen = Set<MetricNodeID>()
        var invalid: [MetricNodeID: MetricInvalidReason] = [:]
        for item in items {
            let node = item.snapshot.node
            if !seen.insert(node).inserted {
                invalid[node] = .duplicateIdentity
            } else if item.computation.hasNonFiniteValue {
                invalid[node] = .nonFiniteValue
            }
        }
        if !invalid.isEmpty { return .rejectedInvalid(invalid) }

        // Causal validity of every member against the live ledger and store.
        var group: [MetricNodeID: String] = [:]
        for item in items { group[item.snapshot.node] = item.computation.outputDigest }
        var stale: [MetricNodeID: [MetricStaleReason]] = [:]
        for item in items {
            let snapshot = item.snapshot
            var reasons = staleness(node: snapshot.node, inputRange: snapshot.inputRange,
                                    effective: snapshot.effectiveEntries, leaf: snapshot.leaf,
                                    upstream: snapshot.upstream, view: results, group: group)
            if item.isReused {
                let existing = results[snapshot.node]
                let unchanged = existing != nil
                    && existing?.provenance.outputDigest == item.computation.outputDigest
                    && existing?.provenance.snapshotFingerprint == snapshot.fingerprint
                    && existing?.provenance.isProvisional == false
                if !unchanged || snapshot.isProvisional { reasons.append(.reusedResultChanged) }
            }
            if !reasons.isEmpty { stale[snapshot.node] = reasons }
        }
        if !stale.isEmpty { return .rejectedStale(stale) }

        // Build the commit.
        let now = clock()
        var changed: [MetricNodeID] = []
        var written: [MetricNodeID: MetricPublishedResult] = [:]
        for item in items where !item.isReused {
            let node = item.snapshot.node
            if results[node]?.provenance.outputDigest != item.computation.outputDigest { changed.append(node) }
            let provenance = MetricProvenance(snapshot: item.snapshot, computation: item.computation,
                                              publicationGeneration: generation + 1, publishedAtUnix: now)
            written[node] = MetricPublishedResult(node: node, outcome: item.computation.outcome,
                                                  provenance: provenance)
        }
        let settledNow = settledResultsLocked(overlay: written, stampGeneration: generation + 1)
        var committed = written
        for result in settledNow { committed[result.node] = result }
        if committed.isEmpty { return .published(generation: generation, changedNodes: []) }

        let nextGeneration = (changed.isEmpty && settledNow.isEmpty) ? generation : generation + 1
        if nextGeneration != generation + 1 {
            committed = committed.mapValues { result in
                var provenance = result.provenance
                provenance.publicationGeneration = nextGeneration
                return MetricPublishedResult(node: result.node, outcome: result.outcome, provenance: provenance)
            }
        }
        let ordered = committed.values.sorted { $0.node.description < $1.node.description }

        // Commit point. From here a cancel() can no longer prevent publication.
        publicationBoundaryHook?()
        if let token, !token.beginCommit() { return .rejectedCancelled(nodes) }
        do {
            try persistence?.persist(results: ordered, ledger: ledger)
        } catch {
            token?.abortCommit()
            return .rejectedPersistence(String(describing: error))
        }
        for result in ordered { results[result.node] = result }
        generation = nextGeneration
        token?.finishCommit()
        return .published(generation: nextGeneration, changedNodes: changed)
    }

    /// Settles provisional results whose dependencies became settled without any
    /// new publication (for example an upstream that was re-evaluated and reused).
    /// A failed persistence leaves the results provisional: nothing is falsely settled.
    @discardableResult
    func settle() -> MetricPublishOutcome {
        lock.lock()
        defer { lock.unlock() }
        let settledNow = settledResultsLocked(overlay: [:], stampGeneration: generation + 1)
        guard !settledNow.isEmpty else { return .published(generation: generation, changedNodes: []) }
        let ordered = settledNow.sorted { $0.node.description < $1.node.description }
        do {
            try persistence?.persist(results: ordered, ledger: ledger)
        } catch {
            return .rejectedPersistence(String(describing: error))
        }
        for result in ordered { results[result.node] = result }
        generation += 1
        return .published(generation: generation, changedNodes: [])
    }

    // MARK: Dependency states and settlement (lock held by caller)

    private func dependencyStateLocked(_ upstream: MetricNodeID,
                                       required: Bool,
                                       pending: Bool,
                                       view: [MetricNodeID: MetricPublishedResult],
                                       memo: inout [MetricNodeID: Bool]) -> MetricDependencyState {
        if pending { return .provisional }
        guard let result = view[upstream] else { return required ? .missing : .notApplicable }
        if !reasonsLocked(result, view: view, group: [:]).isEmpty { return .stale }
        if result.provenance.isProvisional { return .available }
        return canonicalLocked(upstream, view: view, memo: &memo) ? .settled : .provisional
    }

    /// Every dependency of a result must currently be settled, or be an optional
    /// dependency with no result. A required dependency with no result never settles.
    private func upstreamsSettledLocked(_ stamps: [MetricUpstreamStamp],
                                        view: [MetricNodeID: MetricPublishedResult],
                                        memo: inout [MetricNodeID: Bool]) -> Bool {
        for stamp in stamps {
            guard view[stamp.node] != nil else {
                if stamp.required { return false }
                continue
            }
            guard canonicalLocked(stamp.node, view: view, memo: &memo) else { return false }
        }
        return true
    }

    /// Settles provisional results whose dependencies are now settled. Settlement
    /// depends only on states and freshness, never on output digests, so an
    /// upstream re-published with identical numbers still settles its dependents.
    /// Processed dependencies-first so a chain settles in one pass.
    private func settledResultsLocked(overlay: [MetricNodeID: MetricPublishedResult],
                                      stampGeneration: Int) -> [MetricPublishedResult] {
        var view = results
        for (node, result) in overlay { view[node] = result }
        let provisionalNodes = Set(view.values.filter { $0.provenance.isProvisional }.map { $0.node })
            .filter { graph.spec(for: $0) != nil }
        guard !provisionalNodes.isEmpty else { return [] }

        var memo: [MetricNodeID: Bool] = [:]
        var settled: [MetricPublishedResult] = []
        for node in graph.executionOrder(provisionalNodes) {
            guard let result = view[node], result.provenance.isProvisional else { continue }
            let stored = result.provenance
            guard reasonsLocked(result, view: view, group: [:]).isEmpty else { continue }
            guard upstreamsSettledLocked(stored.upstream, view: view, memo: &memo) else { continue }
            var provenance = stored
            provenance.isProvisional = false
            provenance.upstream = stored.upstream.map { stamp in
                if stamp.state.permitsSettlement { return stamp }
                let newState: MetricDependencyState = view[stamp.node] == nil ? .notApplicable : .settled
                return stamp.with(state: newState)
            }
            provenance.publicationGeneration = stampGeneration
            let updated = MetricPublishedResult(node: node, outcome: result.outcome, provenance: provenance)
            view[node] = updated
            memo.removeValue(forKey: node)
            settled.append(updated)
        }
        return settled
    }

    private func canonicalLocked(_ node: MetricNodeID,
                                 view: [MetricNodeID: MetricPublishedResult],
                                 memo: inout [MetricNodeID: Bool]) -> Bool {
        if let cached = memo[node] { return cached }
        memo[node] = false   // also guards against a malformed cyclic graph
        guard let result = view[node], !result.provenance.isProvisional else { return false }
        guard reasonsLocked(result, view: view, group: [:]).isEmpty else { return false }
        guard upstreamsSettledLocked(result.provenance.upstream, view: view, memo: &memo) else { return false }
        memo[node] = true
        return true
    }

    private func reasonsLocked(_ result: MetricPublishedResult,
                               view: [MetricNodeID: MetricPublishedResult],
                               group: [MetricNodeID: String]) -> [MetricStaleReason] {
        let stored = result.provenance
        return staleness(node: result.node, inputRange: stored.inputRange, effective: stored.effectiveRevisions,
                         leaf: stored.leaf, upstream: stored.upstream, view: view, group: group)
    }

    private func staleness(node: MetricNodeID,
                           inputRange: MetricTimeRange,
                           effective: [MetricRevisionEntry],
                           leaf: MetricLeafStamp,
                           upstream: [MetricUpstreamStamp],
                           view: [MetricNodeID: MetricPublishedResult],
                           group: [MetricNodeID: String]) -> [MetricStaleReason] {
        guard let spec = graph.spec(for: node) else { return [.unknownNode] }
        var reasons: [MetricStaleReason] = []
        if spec.inputRange != inputRange { reasons.append(.inputRangeChanged) }
        let requiredMatches = upstream.allSatisfy { $0.required == spec.isRequired($0.node) }
        let upstreamMatches = Set(spec.upstream) == Set(upstream.map { $0.node })
        let componentsMatch = spec.components == Set(effective.map { $0.component })
        if !(requiredMatches && upstreamMatches && componentsMatch) {
            reasons.append(.dependencySpecChanged)
        }
        for entry in effective {
            let current = ledger.effectiveRevision(entry.component, over: spec.inputRange,
                                                   ownerDayKey: node.dayKey)
            if current != entry.revision {
                reasons.append(.componentChanged(entry.component, captured: entry.revision, current: current))
            }
        }
        let currentLeaf = ledger.leafStamp(for: node)
        if currentLeaf != leaf {
            reasons.append(.leafChanged(captured: leaf, current: currentLeaf))
        }
        for stamp in upstream {
            let expected: String? = group[stamp.node] ?? view[stamp.node]?.provenance.outputDigest
            if expected != stamp.digest { reasons.append(.upstreamChanged(stamp.node)) }
        }
        return reasons
    }
}

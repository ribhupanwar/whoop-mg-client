import Foundation

/// Cooperative cancellation with an explicit commit point.
///
/// States: `active` -> `cancelled`, or `active` -> `committing` -> `committed`.
/// The publication gate moves a token to `committing` under its own lock
/// *before* it persists and publishes. `cancel()` therefore has a precise,
/// race-free meaning:
///
/// - returns `true`: the execution can no longer publish;
/// - returns `false`: publication already started or finished (it linearises
///   before the cancellation). If durable persistence then fails, a cancel
///   that arrived during the commit is honoured (the token ends `cancelled`).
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
    /// The node's upstream set or revision components no longer match the
    /// current dependency graph (the specification the snapshot was built from).
    case dependencySpecChanged
    case componentChanged(MetricRevisionComponent, captured: Int, current: Int)
    case upstreamChanged(MetricNodeID)
    /// A reused group member is no longer the published result it was
    /// captured against.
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
    /// `true` when `computation` is the already-published result being reused
    /// as a member of the group. Reused members are still validated (so the
    /// group is internally consistent) but are not rewritten.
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
    /// Non-nil when the ledger change could not be made durable. The change
    /// is then NOT recorded (the in-memory ledger is untouched) and the caller
    /// must retry; a correction is never silently dropped.
    let persistenceError: String?

    init(change: MetricChange?, affected: Set<MetricNodeID>, persistenceError: String? = nil) {
        self.change = change
        self.affected = affected
        self.persistenceError = persistenceError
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
/// 2. `persistLedger(_:)` is atomic and durable for the ledger alone. It is
///    called for every input change *before* the change becomes visible, so a
///    correction that was acknowledged is never lost to a crash.
/// 3. The stored ledger is always at least as new as every stored result's
///    captured revisions (the gate guarantees the call order; the store must
///    not reorder it).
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

    /// Rebuilds a gate from durable state. A ledger that fails verification
    /// aborts the restore (nothing restored beside it can be trusted). Each
    /// result is verified individually: self-consistency, no duplicate
    /// identity, and never ahead of the ledger (a result that captured a
    /// revision the ledger has not reached means the ledger was rolled back).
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
            let provenance = result.provenance
            if MetricRevisionComponent.allCases.contains(where: { provenance.capturedVector[$0] > ledger.vector[$0] }) {
                rejected[node] = "captured revision is ahead of the restored ledger"
                continue
            }
            let ahead = provenance.effectiveRevisions.contains { entry in
                ledger.effectiveRevision(entry.component, over: provenance.inputRange,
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

    /// Records an input change atomically with respect to publication. The
    /// change is made durable first; if that fails the ledger is left
    /// untouched and `persistenceError` is set.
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
                                upstream: provenance.upstream, view: results, group: [:])
        return reasons.isEmpty ? .current : .stale(reasons)
    }

    /// A result is canonical when it is published, not provisional, fresh, and
    /// every upstream result it consumed is itself canonical. Freshness alone
    /// does not imply this: a fresh result built on a stale or provisional
    /// upstream is not canonical.
    func isCanonical(_ node: MetricNodeID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var memo: [MetricNodeID: Bool] = [:]
        return canonicalLocked(node, view: results, memo: &memo)
    }

    // MARK: Capture

    /// Captures a node's exact inputs, including the frozen upstream values.
    /// `provisionalUpstream` supplies stamps for same-group upstream results
    /// that are not published yet; `pendingUpstream` marks upstream work still
    /// queued. The snapshot is provisional when any upstream is pending, stale,
    /// provisional or has a non-canonical ancestor.
    func capture(_ node: MetricNodeID,
                 inputPayloadDigest: String? = nil,
                 provisionalUpstream: [MetricUpstreamStamp] = [],
                 pendingUpstream: Set<MetricNodeID> = []) -> MetricSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let spec = graph.spec(for: node) else { return nil }
        var memo: [MetricNodeID: Bool] = [:]
        var stamps: [MetricUpstreamStamp] = []
        for up in spec.upstream {
            if let override = provisionalUpstream.first(where: { $0.node == up }) {
                stamps.append(override)
                continue
            }
            guard let result = results[up] else {
                stamps.append(MetricUpstreamStamp(node: up, digest: nil, outcome: nil,
                                                  settled: !pendingUpstream.contains(up)))
                continue
            }
            let settled = !pendingUpstream.contains(up) && canonicalLocked(up, view: results, memo: &memo)
            stamps.append(MetricUpstreamStamp(node: up, digest: result.provenance.outputDigest,
                                              outcome: result.outcome, settled: settled))
        }
        let provisional = stamps.contains { !$0.settled }
        return MetricSnapshot.make(spec: spec, ledger: ledger, upstream: stamps,
                                   inputPayloadDigest: inputPayloadDigest, isProvisional: provisional)
    }

    /// `assumingGroup` supplies the output digests of same-group members that
    /// are computed but not yet published.
    func staleness(of snapshot: MetricSnapshot,
                   assumingGroup group: [MetricNodeID: String] = [:]) -> [MetricStaleReason] {
        lock.lock()
        defer { lock.unlock() }
        return staleness(node: snapshot.node, inputRange: snapshot.inputRange,
                         effective: snapshot.effectiveEntries, upstream: snapshot.upstream,
                         view: results, group: group)
    }

    // MARK: Publish

    /// Atomic group commit. Every member (reused ones included) is verified
    /// first; if any is stale, invalid or the token is cancelled, nothing is
    /// committed. On success the commit also settles any provisional result
    /// whose dependencies are now canonical, even when output is unchanged.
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

        // Freshness of every member against the live ledger and store.
        var group: [MetricNodeID: String] = [:]
        for item in items { group[item.snapshot.node] = item.computation.outputDigest }
        var stale: [MetricNodeID: [MetricStaleReason]] = [:]
        for item in items {
            let snapshot = item.snapshot
            var reasons = staleness(node: snapshot.node, inputRange: snapshot.inputRange,
                                    effective: snapshot.effectiveEntries,
                                    upstream: snapshot.upstream, view: results, group: group)
            if item.isReused {
                let existing = results[snapshot.node]
                let unchanged = existing != nil
                    && existing?.provenance.outputDigest == item.computation.outputDigest
                    && existing?.provenance.snapshotFingerprint == snapshot.fingerprint
                    && existing?.provenance.isProvisional == false
                if !unchanged { reasons.append(.reusedResultChanged) }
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
        let settled = settledResultsLocked(overlay: written, stampGeneration: generation + 1)
        var final = written
        for result in settled { final[result.node] = result }
        if final.isEmpty { return .published(generation: generation, changedNodes: []) }

        let nextGeneration = (changed.isEmpty && settled.isEmpty) ? generation : generation + 1
        if nextGeneration != generation + 1 {
            final = final.mapValues { result in
                var provenance = result.provenance
                provenance.publicationGeneration = nextGeneration
                return MetricPublishedResult(node: result.node, outcome: result.outcome, provenance: provenance)
            }
        }
        let ordered = final.values.sorted { $0.node.description < $1.node.description }

        // Commit point. From here a cancel() can no longer prevent publication.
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

    /// Settles provisional results whose dependencies became canonical without
    /// any new publication (for example an upstream node that was re-evaluated
    /// and reused). Returns the unchanged generation when nothing settled.
    @discardableResult
    func settle() -> MetricPublishOutcome {
        lock.lock()
        defer { lock.unlock() }
        let settled = settledResultsLocked(overlay: [:], stampGeneration: generation + 1)
        guard !settled.isEmpty else { return .published(generation: generation, changedNodes: []) }
        let ordered = settled.sorted { $0.node.description < $1.node.description }
        do {
            try persistence?.persist(results: ordered, ledger: ledger)
        } catch {
            return .rejectedPersistence(String(describing: error))
        }
        for result in ordered { results[result.node] = result }
        generation += 1
        return .published(generation: generation, changedNodes: [])
    }

    // MARK: Settlement and verification (lock held by caller)

    /// A provisional result settles when every upstream digest it consumed is
    /// still the published one, it is itself fresh, and every upstream result
    /// is canonical. Output digests play no part in whether it settles, so an
    /// upstream that re-publishes identical numbers still settles dependents.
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
            guard let result = view[node] else { continue }
            let stored = result.provenance
            let reasons = staleness(node: node, inputRange: stored.inputRange,
                                    effective: stored.effectiveRevisions,
                                    upstream: stored.upstream, view: view, group: [:])
            guard reasons.isEmpty else { continue }
            var upstreamCanonical = true
            for stamp in stored.upstream where view[stamp.node] != nil {
                if !canonicalLocked(stamp.node, view: view, memo: &memo) {
                    upstreamCanonical = false
                    break
                }
            }
            guard upstreamCanonical else { continue }
            var provenance = stored
            provenance.isProvisional = false
            provenance.upstream = stored.upstream.map { $0.markedSettled() }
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
        let stored = result.provenance
        let reasons = staleness(node: node, inputRange: stored.inputRange,
                                effective: stored.effectiveRevisions,
                                upstream: stored.upstream, view: view, group: [:])
        guard reasons.isEmpty else { return false }
        for stamp in stored.upstream where view[stamp.node] != nil {
            if !canonicalLocked(stamp.node, view: view, memo: &memo) { return false }
        }
        memo[node] = true
        return true
    }

    private func staleness(node: MetricNodeID,
                           inputRange: MetricTimeRange,
                           effective: [MetricRevisionEntry],
                           upstream: [MetricUpstreamStamp],
                           view: [MetricNodeID: MetricPublishedResult],
                           group: [MetricNodeID: String]) -> [MetricStaleReason] {
        guard let spec = graph.spec(for: node) else { return [.unknownNode] }
        var reasons: [MetricStaleReason] = []
        if spec.inputRange != inputRange { reasons.append(.inputRangeChanged) }
        if Set(spec.upstream) != Set(upstream.map { $0.node })
            || spec.components != Set(effective.map { $0.component }) {
            reasons.append(.dependencySpecChanged)
        }
        for entry in effective {
            let current = ledger.effectiveRevision(entry.component, over: spec.inputRange,
                                                   ownerDayKey: node.dayKey)
            if current != entry.revision {
                reasons.append(.componentChanged(entry.component, captured: entry.revision, current: current))
            }
        }
        for stamp in upstream {
            let expected: String? = group[stamp.node] ?? view[stamp.node]?.provenance.outputDigest
            if expected != stamp.digest { reasons.append(.upstreamChanged(stamp.node)) }
        }
        return reasons
    }
}

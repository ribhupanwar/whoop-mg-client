import Foundation

// Immutable calculation inputs, results and durable provenance.

enum MetricMissingReason: String, Codable, Hashable, Sendable {
    case noInput
    case insufficientCoverage
    case notYetAvailable
    case sourceUnavailable
    case upstreamMissing
    case nonFinite
}

/// A result is either a finite measured value or explicitly missing. Missing
/// data is never coerced to zero.
enum MetricOutcome: Codable, Hashable, Sendable {
    case value(Double)
    case missing(MetricMissingReason)

    static func measured(_ value: Double?, missingReason: MetricMissingReason = .noInput) -> MetricOutcome {
        guard let value else { return .missing(missingReason) }
        return value.isFinite ? .value(value) : .missing(.nonFinite)
    }

    var value: Double? {
        if case .value(let number) = self { return number }
        return nil
    }

    var validity: MetricValidity {
        switch self {
        case .value: return .valid
        case .missing(let reason): return .missing(reason)
        }
    }
}

enum MetricValidity: Codable, Hashable, Sendable {
    case valid
    case missing(MetricMissingReason)
}

/// What a calculation produced. `payloadDigest` lets richer payloads (stages,
/// series) take part in change detection without the engine knowing their shape.
struct MetricComputation: Hashable, Sendable {
    let outcome: MetricOutcome
    let payloadDigest: String?

    init(outcome: MetricOutcome, payloadDigest: String? = nil) {
        self.outcome = outcome
        self.payloadDigest = payloadDigest
    }

    /// `.value(.nan)` / `.value(.infinity)` can be built directly (bypassing
    /// `MetricOutcome.measured`). Such a computation is never published,
    /// persisted or memoised.
    var hasNonFiniteValue: Bool {
        if case .value(let number) = outcome { return !number.isFinite }
        return false
    }

    var outputDigest: String {
        var digest = MetricDigest(tag: 0xA2)
        switch outcome {
        case .value(let number):
            digest.add(Int(1))
            digest.add(number)
        case .missing(let reason):
            digest.add(Int(0))
            digest.add(reason.rawValue)
        }
        digest.add(optional: payloadDigest)
        return digest.finalize()
    }
}

struct MetricRevisionEntry: Codable, Hashable, Sendable {
    let component: MetricRevisionComponent
    let revision: Int
}

/// State of one upstream dependency at the moment a snapshot was captured.
///
/// - `available`: a fresh published value whose own settlement is still pending.
/// - `missing`: a REQUIRED dependency with no published result. Never settled.
/// - `stale`: published, but built against superseded causal inputs.
/// - `provisional`: pending in the queue, or resting on history that has not settled.
/// - `notApplicable`: an OPTIONAL dependency with no published result.
/// - `settled`: fresh and canonical all the way down. Only this state (and
///   `notApplicable`) lets a dependent become canonical.
enum MetricDependencyState: String, Codable, Hashable, Sendable {
    case available
    case missing
    case stale
    case provisional
    case notApplicable
    case settled

    var permitsSettlement: Bool { self == .settled || self == .notApplicable }
}

/// One upstream input exactly as a calculation saw it.
///
/// - `digest` is the output digest of the upstream result (`nil`: no published result).
/// - `outcome` is the frozen upstream value; calculations read it only through
///   `MetricComputeContext`. It is stripped (`durable`) before provenance is persisted.
/// - `state` is tracked separately from `digest`, so an upstream that is
///   re-published with identical numbers can still settle its dependents.
/// - `required` is the dependency edge's declared requirement.
struct MetricUpstreamStamp: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let digest: String?
    let outcome: MetricOutcome?
    let state: MetricDependencyState
    let required: Bool

    init(node: MetricNodeID, digest: String?, outcome: MetricOutcome?,
         state: MetricDependencyState, required: Bool) {
        self.node = node
        self.digest = digest
        self.outcome = outcome
        self.state = state
        self.required = required
    }

    /// Provenance form: no frozen value.
    var durable: MetricUpstreamStamp {
        MetricUpstreamStamp(node: node, digest: digest, outcome: nil, state: state, required: required)
    }

    func with(state newState: MetricDependencyState) -> MetricUpstreamStamp {
        MetricUpstreamStamp(node: node, digest: digest, outcome: outcome, state: newState, required: required)
    }
}

/// Identity of the leaf input a calculation consumed: which lineage (epoch),
/// which committed mutation (revision) and what it contained (digest).
/// A repeated payload committed later has a different revision, so it never matches.
struct MetricLeafStamp: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let epoch: String
    let revision: Int
    let digest: String?
}

/// Immutable calculation inputs with their exact revisions. A calculation
/// publishes only if every one of these is still current.
struct MetricSnapshot: Hashable, Sendable {
    let node: MetricNodeID
    let capturedVector: MetricRevisionVector
    let inputRange: MetricTimeRange
    let effectiveEntries: [MetricRevisionEntry]
    let leaf: MetricLeafStamp
    /// The frozen leaf payload the calculation reads. Captured atomically with `leaf`.
    let leafPayload: MetricLeafPayload?
    let upstream: [MetricUpstreamStamp]
    let isProvisional: Bool
    let fingerprint: String

    /// Frozen upstream values, keyed by node. Absent: the upstream had no result.
    var frozenUpstreamOutcomes: [MetricNodeID: MetricOutcome] {
        var map: [MetricNodeID: MetricOutcome] = [:]
        for stamp in upstream {
            if let outcome = stamp.outcome { map[stamp.node] = outcome }
        }
        return map
    }

    static func make(spec: MetricNodeSpec,
                     ledger: MetricRevisionLedger,
                     upstream: [MetricUpstreamStamp]) -> MetricSnapshot {
        var entries: [MetricRevisionEntry] = []
        for component in MetricRevisionComponent.allCases where spec.components.contains(component) {
            let revision = ledger.effectiveRevision(component, over: spec.inputRange,
                                                    ownerDayKey: spec.id.dayKey)
            entries.append(MetricRevisionEntry(component: component, revision: revision))
        }
        let sortedUpstream = upstream.sorted { $0.node.description < $1.node.description }
        let leaf = ledger.leafStamp(for: spec.id)
        let leafPayload = ledger.leafRecord(for: spec.id)?.payload

        // The fingerprint covers identity, range, revisions, the leaf stamp and
        // upstream digests. It deliberately excludes dependency states and frozen
        // values, so settling a provisional result never changes its identity.
        var digest = MetricDigest(tag: 0xB2)
        digest.add(spec.id.kind.rawValue)
        digest.add(spec.id.dayKey)
        digest.add(spec.inputRange.start)
        digest.add(spec.inputRange.end)
        for entry in entries {
            digest.add(entry.component.rawValue)
            digest.add(entry.revision)
            digest.add(ledger.vector.descriptor(for: entry.component))
        }
        digest.add(ledger.epoch)
        digest.add(leaf.revision)
        digest.add(optional: leaf.digest)
        for stamp in sortedUpstream {
            digest.add(stamp.node.description)
            digest.add(optional: stamp.digest)
            digest.add(stamp.required)
        }

        return MetricSnapshot(node: spec.id,
                              capturedVector: ledger.vector,
                              inputRange: spec.inputRange,
                              effectiveEntries: entries,
                              leaf: leaf,
                              leafPayload: leafPayload,
                              upstream: sortedUpstream,
                              isProvisional: sortedUpstream.contains { !$0.state.permitsSettlement },
                              fingerprint: digest.finalize())
    }
}

/// Durable record of how a published value was produced. Codable so a
/// persistence layer can store it unchanged.
///
/// `publicationGeneration`, `isProvisional` and `upstream` are mutable only so
/// the publication gate can settle a provisional result in place without
/// recomputing it.
struct MetricProvenance: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let deviceIdentifier: String?
    let calculationVersion: Int
    let capturedVector: MetricRevisionVector
    let effectiveRevisions: [MetricRevisionEntry]
    let inputRange: MetricTimeRange
    let leaf: MetricLeafStamp
    var upstream: [MetricUpstreamStamp]
    let snapshotFingerprint: String
    let payloadDigest: String?
    let outputDigest: String
    var publicationGeneration: Int
    let publishedAtUnix: Int
    let validity: MetricValidity
    var isProvisional: Bool

    init(snapshot: MetricSnapshot, computation: MetricComputation,
         publicationGeneration: Int, publishedAtUnix: Int) {
        node = snapshot.node
        deviceIdentifier = snapshot.capturedVector.deviceIdentifier
        calculationVersion = snapshot.capturedVector.algorithmVersion
        capturedVector = snapshot.capturedVector
        effectiveRevisions = snapshot.effectiveEntries
        inputRange = snapshot.inputRange
        leaf = snapshot.leaf
        upstream = snapshot.upstream.map { $0.durable }
        snapshotFingerprint = snapshot.fingerprint
        payloadDigest = computation.payloadDigest
        outputDigest = computation.outputDigest
        self.publicationGeneration = publicationGeneration
        self.publishedAtUnix = publishedAtUnix
        validity = computation.outcome.validity
        isProvisional = snapshot.isProvisional
    }
}

struct MetricPublishedResult: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let outcome: MetricOutcome
    let provenance: MetricProvenance
}

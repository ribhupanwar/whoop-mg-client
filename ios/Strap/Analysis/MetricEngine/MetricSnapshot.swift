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

/// Output digest of an upstream node as seen by a calculation. `nil` means the
/// upstream node had no published result.
struct MetricUpstreamStamp: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let digest: String?
}

/// Immutable calculation inputs with their exact revisions. A calculation
/// publishes only if every one of these is still current.
struct MetricSnapshot: Hashable, Sendable {
    let node: MetricNodeID
    let capturedVector: MetricRevisionVector
    let inputRange: MetricTimeRange
    let effectiveEntries: [MetricRevisionEntry]
    let upstream: [MetricUpstreamStamp]
    let inputPayloadDigest: String?
    let isProvisional: Bool
    let fingerprint: String

    static func make(spec: MetricNodeSpec,
                     ledger: MetricRevisionLedger,
                     upstream: [MetricUpstreamStamp],
                     inputPayloadDigest: String?,
                     isProvisional: Bool) -> MetricSnapshot {
        var entries: [MetricRevisionEntry] = []
        for component in MetricRevisionComponent.allCases where spec.components.contains(component) {
            let revision = ledger.effectiveRevision(component, over: spec.inputRange,
                                                    ownerDayKey: spec.id.dayKey)
            entries.append(MetricRevisionEntry(component: component, revision: revision))
        }
        let sortedUpstream = upstream.sorted { $0.node.description < $1.node.description }

        var digest = MetricDigest(tag: 0xB1)
        digest.add(spec.id.kind.rawValue)
        digest.add(spec.id.dayKey)
        digest.add(spec.inputRange.start)
        digest.add(spec.inputRange.end)
        for entry in entries {
            digest.add(entry.component.rawValue)
            digest.add(entry.revision)
            digest.add(ledger.vector.descriptor(for: entry.component))
        }
        for stamp in sortedUpstream {
            digest.add(stamp.node.description)
            digest.add(optional: stamp.digest)
        }
        digest.add(optional: inputPayloadDigest)

        return MetricSnapshot(node: spec.id, capturedVector: ledger.vector, inputRange: spec.inputRange,
                              effectiveEntries: entries, upstream: sortedUpstream,
                              inputPayloadDigest: inputPayloadDigest, isProvisional: isProvisional,
                              fingerprint: digest.finalize())
    }
}

/// Durable record of how a published value was produced. Codable so a
/// persistence layer (SQLite / `HistoryAnalysisCache`) can store it unchanged.
struct MetricProvenance: Codable, Hashable, Sendable {
    let node: MetricNodeID
    let deviceIdentifier: String?
    let calculationVersion: Int
    let capturedVector: MetricRevisionVector
    let effectiveRevisions: [MetricRevisionEntry]
    let inputRange: MetricTimeRange
    let upstream: [MetricUpstreamStamp]
    let snapshotFingerprint: String
    let payloadDigest: String?
    let outputDigest: String
    let publicationGeneration: Int
    let publishedAtUnix: Int
    let validity: MetricValidity
    let isProvisional: Bool

    init(snapshot: MetricSnapshot, computation: MetricComputation,
         publicationGeneration: Int, publishedAtUnix: Int) {
        node = snapshot.node
        deviceIdentifier = snapshot.capturedVector.deviceIdentifier
        calculationVersion = snapshot.capturedVector.algorithmVersion
        capturedVector = snapshot.capturedVector
        effectiveRevisions = snapshot.effectiveEntries
        inputRange = snapshot.inputRange
        upstream = snapshot.upstream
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

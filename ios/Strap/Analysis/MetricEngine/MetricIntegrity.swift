import Foundation

// Durable-integrity verification for restored revision ledgers and published
// results. Pure functions: they hold no physiology and touch no storage.

extension MetricRevisionLedger {
    /// `nil` when the ledger is internally consistent. A restored ledger must
    /// pass this before any result restored beside it is trusted.
    func integrityProblem() -> String? {
        if epoch.isEmpty { return "missing ledger epoch" }
        for component in MetricRevisionComponent.allCases where vector[component] < 0 {
            return "negative revision counter for \(component.rawValue)"
        }
        var latest: [MetricRevisionComponent: Int] = [:]
        for change in changes {
            if change.revision <= 0 {
                return "non-positive journal revision for \(change.component.rawValue)"
            }
            if change.revision <= (latest[change.component] ?? 0) {
                return "non-monotonic journal revision for \(change.component.rawValue)"
            }
            latest[change.component] = change.revision
        }
        for component in MetricRevisionComponent.allCases where vector[component] != (latest[component] ?? 0) {
            return "revision counter of \(component.rawValue) does not match its journal"
        }
        if leafSequence < 0 { return "negative leaf sequence" }
        var seenNodes = Set<MetricNodeID>()
        var seenRevisions = Set<Int>()
        for record in leafRecords {
            if !seenNodes.insert(record.node).inserted {
                return "duplicate leaf record for \(record.node)"
            }
            if record.revision <= 0 || record.revision > leafSequence {
                return "leaf revision outside the ledger sequence"
            }
            if !seenRevisions.insert(record.revision).inserted {
                return "duplicate leaf revision"
            }
        }
        return nil
    }
}

extension MetricPublishedResult {
    /// `nil` when the record is structurally valid and self-consistent.
    func integrityProblem() -> String? {
        let stored = provenance
        if stored.node != node { return "provenance node does not match result node" }
        if case .value(let number) = outcome, !number.isFinite { return "non-finite metric value" }
        if stored.validity != outcome.validity { return "validity does not match outcome" }
        let recomputed = MetricComputation(outcome: outcome, payloadDigest: stored.payloadDigest).outputDigest
        if recomputed != stored.outputDigest { return "output digest does not match stored outcome" }
        if stored.snapshotFingerprint.isEmpty { return "missing snapshot fingerprint" }
        if stored.publicationGeneration < 0 { return "negative publication generation" }
        if Set(stored.upstream.map { $0.node }).count != stored.upstream.count {
            return "duplicate upstream stamp"
        }
        if Set(stored.effectiveRevisions.map { $0.component }).count != stored.effectiveRevisions.count {
            return "duplicate revision entry"
        }
        if stored.effectiveRevisions.contains(where: { $0.revision < 0 }) { return "negative revision entry" }
        if stored.leaf.node != node { return "leaf stamp node does not match result node" }
        if stored.leaf.epoch.isEmpty { return "missing leaf epoch" }
        if stored.leaf.revision < 0 { return "negative leaf revision" }
        if (stored.leaf.revision == 0) != (stored.leaf.digest == nil) {
            return "leaf digest does not match leaf revision"
        }
        return nil
    }
}

import Foundation

/// Clean-room implementation of Ingest Quarantine Ledger.
///
/// Reverse engineered from Sixteen 2.0.11:
///   "Historical backfill refused: ingest quarantine still holds (raised %s)"
///   "Ingest quality recovered: this pass decoded normally, clearing the quarantine stamp."
///   "Timestamp drops will not count toward the ingest quarantine while this holds, and SET_CLOCK is postponed."
///   Telemetry fields: droppedImplausible, undecoded, rrBundlesRejected, ingestQuarantined.
public enum QuarantineReason: String, Codable, Sendable {
    case corruptFrames = "corruptFrames"
    case truncatedPayload = "truncatedPayload"
    case invalidVersion = "invalidVersion"
    case anomalousDrift = "anomalousDrift"
    case excessiveRejections = "excessiveRejections"
}

public final class IngestQuarantineLedger {
    public static let defaultPassCap: Int = 500

    public let cap: Int
    public private(set) var droppedImplausibleCount: Int = 0
    public private(set) var undecodedCount: Int = 0
    public private(set) var rrBundlesRejectedCount: Int = 0
    public private(set) var quarantinedFramesInPass: Int = 0

    public private(set) var isQuarantined: Bool = false
    public private(set) var quarantinedAt: Date?
    public private(set) var quarantineReason: QuarantineReason?

    public init(quarantineFramesPerPassCap: Int = defaultPassCap) {
        self.cap = quarantineFramesPerPassCap
    }

    /// Records an undecoded or corrupt frame.
    /// Engages ingest quarantine if the per-pass cap is reached.
    @discardableResult
    public func recordUndecodedFrame(
        reason: QuarantineReason = .corruptFrames,
        timestamp: Date = Date()
    ) -> Bool {
        undecodedCount += 1
        quarantinedFramesInPass += 1

        if quarantinedFramesInPass >= cap {
            isQuarantined = true
            quarantineReason = reason
            quarantinedAt = timestamp
        }

        return isQuarantined
    }

    /// Increments count of dropped implausible samples (e.g. out of range HR or future epoch).
    public func recordDroppedImplausible() {
        droppedImplausibleCount += 1
    }

    /// Increments count of rejected R-R interval bundles.
    public func recordRejectedRRBundle() {
        rrBundlesRejectedCount += 1
    }

    /// Evaluates pass completion.
    ///
    /// If the pass decoded valid records with zero quarantined frames, clears
    /// the quarantine stamp ("Ingest quality recovered: this pass decoded normally").
    /// Resets per-pass counter for the next offload.
    public func notePassCompleted(validRecordCount: Int) {
        if validRecordCount > 0 && quarantinedFramesInPass == 0 {
            isQuarantined = false
            quarantineReason = nil
            quarantinedAt = nil
        }
        quarantinedFramesInPass = 0
    }

    /// True when ingest quarantine holds; historical backfill must be refused.
    public var shouldRefuseBackfill: Bool {
        isQuarantined
    }
}

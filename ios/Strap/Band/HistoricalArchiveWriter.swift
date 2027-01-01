import Foundation

/// Serial SQLite transactions; callbacks always arrive on main. Raw captures
/// remain a second pre-ACK recovery source. No whole-archive JSON rewrites.
final class HistoricalArchiveWriter {
    let databaseURL: URL
    private let legacyURL: URL
    private let captureDirectory: URL?
    private let onStepEvidenceCommitted: (() -> Void)?
    private let queue = DispatchQueue(label: "strap.history.archive", qos: .userInitiated, autoreleaseFrequency: .workItem)
    struct RevisionBatch: Equatable {
        let source: String
        let frames: [[UInt8]]
    }

    struct RecoveryAuditReport: Equatable {
        let outcome: HistoryDatabase.SafeRecoveryOutcome
        let recoveredSamples: Int
        let recoveredRevisionFrames: Int
        let recoveredLiveRR: Int
        let skippedUntaggedFiles: [String]
        let partialCaptureFiles: [String]
        let internalGapCount: Int
        let incomplete: Bool
        let reason: String?
    }

    private var database: HistoryDatabase?
    // BandLink numbers chunks from one on each launch. Anchor that sequence
    // once per writer, so late callbacks retain their original ordering.
    private var checkpointBase: UInt64?
    /// One copy-on-write buffer, shared with the returned analysis window.
    /// Owned by the serial archive queue; invalidated on external SQLite writes,
    /// reopen or explicit release. Local changes track the earliest dirty second.
    private struct HydrationWindow {
        let seconds: Int
        let dataVersion: Int64
        let samples: [V18Sample]
    }
    private var hydratedWindow: HydrationWindow?
    private var earliestHydrationChange: Int?
    private var pending: [Int: V18Sample] = [:]
    // Same serial ownership and retry lifetime as pending raw rows. No
    // completion-time device inference, and no publication before commit.
    private var pendingStepEvidence: [Int: DurableStepObservation] = [:]
    private var pendingRevisions: [String: [[UInt8]]] = [:]
    private var pendingRevisionKeys: [String: Set<[UInt8]>] = [:]
    private var pendingLiveRR: [String: LiveRRRecord] = [:]
    private let liveRRRetrySpool: LiveRRRetrySpool
    // Always reconcile retained segments on the first RR operation after launch.
    private var liveRRRetryNeedsReplay = true
    private var liveRRCount: Int?
    private var pendingLegacyLiveRR: LegacyLiveRRInput?
    // These are diagnostic high-water marks, not admission limits. A failed
    // transaction must retain its records; never cap a retry by dropping rows.
    private var historyBacklog = ArchiveBacklogMilestone(minimum: 8192)
    private var revisionBacklog = ArchiveBacklogMilestone(minimum: 4096)
    private var liveRRBacklog = ArchiveBacklogMilestone(minimum: 1024)
    private let hydrationLock = NSLock()
    private var hydrations = 0
    private var _lastRecoveryOutcome: HistoryDatabase.SafeRecoveryOutcome?
    private var _lastRecoveryAudit: RecoveryAuditReport?
    private var streamingV26RespBySource: [String: V26RespiratoryEvidence] = [:]
    private var streamingV20RespBySource: [String: V20OpticalRespiratoryEvidence] = [:]
    private var streamingV26LastUnixBySource: [String: UInt32] = [:]
    private var streamingV20LastUnixBySource: [String: UInt32] = [:]
    private var pendingOpticalRebuildSources: Set<String> = []
    private let opticalMaintenanceLock = NSLock()
    private var opticalMaintenancePaused = false
    private var allowsOpticalMaintenance: Bool {
        opticalMaintenanceLock.lock()
        defer { opticalMaintenanceLock.unlock() }
        return !opticalMaintenancePaused
    }

    func setOpticalMaintenancePaused(_ paused: Bool) {
        opticalMaintenanceLock.lock()
        let changed = opticalMaintenancePaused != paused
        opticalMaintenancePaused = paused
        opticalMaintenanceLock.unlock()
        if changed && !paused {
            queue.async { self.scheduleCoalescedOpticalBurstRebuild() }
        }
    }

    private struct PendingCaptureRegistration {
        let filename: String
        let source: String
        let confidence: String
    }

    private struct PendingCaptureCheckpoint {
        let url: URL
        let filename: String
        let source: String
        let fileSize: Int64
        let modifiedUnix: Double
        let status: String
    }

    private var pendingCaptureRegistrations: [PendingCaptureRegistration] = []
    private var pendingCaptureCheckpoints: [PendingCaptureCheckpoint] = []
    private var _captureSourceConflictCount = 0
    // Only strict backup admission consumes this flag. A failed issue-receipt
    // write cannot fail an ordinary raw commit or retire its pending records.
    private var backupCaptureMetadataJournalUncertain = false
    private var scheduledOpticalRebuildWorkItem: DispatchWorkItem?
    private var lastOpticalRebuildErrorBySource: [String: Error] = [:]

    var captureSourceConflictCount: Int {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return _captureSourceConflictCount
    }

    init(url: URL, captureDirectory: URL? = nil,
         onStepEvidenceCommitted: (() -> Void)? = nil) {
        self.onStepEvidenceCommitted = onStepEvidenceCommitted
        legacyURL = url
        self.captureDirectory = captureDirectory
        databaseURL = url.deletingPathExtension().appendingPathExtension("sqlite")
        // The production writer supplies Documents/captures. Tests and custom
        // archives without a capture directory use their own isolated sibling.
        let root = captureDirectory ?? url.deletingLastPathComponent()
        liveRRRetrySpool = LiveRRRetrySpool(directory: root.appendingPathComponent(
            "live-rr-retry", isDirectory: true))
    }

    var lastRecoveryOutcome: HistoryDatabase.SafeRecoveryOutcome? {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return _lastRecoveryOutcome
    }

    var lastRecoveryAudit: RecoveryAuditReport? {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return _lastRecoveryAudit
    }

    /// Times the analysis window was decoded from SQLite by this writer.
    /// A counter only: it carries no health data and is safe to log.
    var hydrationCount: Int {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return hydrations
    }

    private func noteHydration() {
        hydrationLock.lock(); hydrations += 1; hydrationLock.unlock()
    }

    func merge(_ incoming: [V18Sample], completion: @escaping (Result<[V18Sample], Error>) -> Void) {
        mergeReportingProgress(incoming) { result in
            completion(result.map { $0.samples })
        }
    }

    /// Preserve the legacy callers' combined result. New archive-state consumers
    /// must distinguish a committed transaction from a later failed local read.
    func mergeReportingProgress(_ incoming: [V18Sample],
                                checkpoint: HistoryDatabase.SyncCheckpoint? = nil,
                                revisionBatches: [RevisionBatch] = [],
                                stepEvidenceSource: String? = nil,
                                windowSeconds: Int = 72 * 3600, incremental: Bool = false,
                                completion: @escaping (Result<(samples: [V18Sample], progress: HistoryDatabase.CommitProgress), Error>) -> Void) {
        mergeReportingCommitAndHydrationProgress(incoming, checkpoint: checkpoint,
            revisionBatches: revisionBatches, stepEvidenceSource: stepEvidenceSource,
            windowSeconds: windowSeconds, incremental: incremental) { result in
            completion(result.flatMap { report in
                report.hydration.map { (samples: $0, progress: report.progress) }
            })
        }
    }

    struct CommitAndHydrationProgress {
        let progress: HistoryDatabase.CommitProgress
        let hydration: Result<[V18Sample], Error>
    }

    /// Failure of the outer result means no successful commit receipt was
    /// returned. A failure of only hydration cannot invalidate that receipt.
    func mergeReportingCommitAndHydrationProgress(_ incoming: [V18Sample],
                                checkpoint: HistoryDatabase.SyncCheckpoint? = nil,
                                revisionBatches: [RevisionBatch] = [],
                                stepEvidenceSource: String? = nil,
                                windowSeconds: Int = 72 * 3600, incremental: Bool = false,
                                completion: @escaping (Result<CommitAndHydrationProgress, Error>) -> Void) {
        queue.async {
            let result: Result<CommitAndHydrationProgress, Error> = Result {
                let progress = try self.commit(incoming, token: nil, checkpoint: checkpoint,
                    revisionBatches: revisionBatches, stepEvidenceSource: stepEvidenceSource)
                let hydration: Result<[V18Sample], Error> = Result {
                    let db = try self.open()
                    let boundedWindow = min(max(0, windowSeconds),
                                            SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds)
                    let extended = boundedWindow > SleepUpgradeReconciliation.steadyHydrationWindowSeconds
                    // Reuse an unchanged steady or extended snapshot. Incremental
                    // suffix reads remain restricted to the existing opt-in/upgrade paths.
                    return try self.hydrateWindow(seconds: boundedWindow, database: db,
                                                  allowIncremental: extended || incremental)
                }
                return CommitAndHydrationProgress(progress: progress, hydration: hydration)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func hydrateWindow(seconds: Int, database: HistoryDatabase,
                               allowIncremental: Bool) throws -> [V18Sample] {
        let version = try database.hydrationDataVersion()
        if let previous = hydratedWindow, previous.seconds == seconds, previous.dataVersion == version {
            guard let dirtyFrom = earliestHydrationChange else { return previous.samples }
            if allowIncremental, let tail = try database.newestHistoryUnix() {
                let (start, overflow) = tail.subtractingReportingOverflow(seconds)
                let lower = overflow ? Int.min : start
                let boundary = max(lower, dirtyFrom)
                let prefix = DailyAnalysis.rows(in: previous.samples, from: lower, through: boundary)
                    .prefix(while: { $0.unix < boundary })
                let suffix = try database.samples(from: boundary, through: tail)
                noteHydration()
                if try database.hydrationDataVersion() == version {
                    if prefix.isEmpty {
                        hydratedWindow = HydrationWindow(seconds: seconds, dataVersion: version, samples: suffix)
                        earliestHydrationChange = nil
                        return suffix
                    }
                    var samples: [V18Sample] = []
                    samples.reserveCapacity(prefix.count + suffix.count)
                    samples.append(contentsOf: prefix)
                    samples.append(contentsOf: suffix)
                    hydratedWindow = HydrationWindow(seconds: seconds, dataVersion: version, samples: samples)
                    earliestHydrationChange = nil
                    return samples
                }
            }
        }

        hydratedWindow = nil
        earliestHydrationChange = nil
        let fullReadVersion = try database.hydrationDataVersion()
        let samples = try database.recentSamples(windowSeconds: seconds)
        noteHydration()
        if try database.hydrationDataVersion() == fullReadVersion {
            hydratedWindow = HydrationWindow(seconds: seconds, dataVersion: fullReadVersion, samples: samples)
        }
        return samples
    }

    /// Release cached decoded rows. SQLite retains every durable measurement.
    func discardExtendedHydration() {
        queue.async {
            self.hydratedWindow = nil
            self.earliestHydrationChange = nil
        }
    }

    /// A process-local ordinal is not the durable database checkpoint
    /// sequence. Keep both namespaces explicit in the optional freshness proof.
    struct WarmPriorEmptyDrainFrontier: Equatable, Sendable {
        let localCheckpointSequence: UInt64
        let checkpointBase: UInt64
        let frontier: HistoryDatabase.PriorEmptyDrainFrontier
    }

    struct WarmEmptyDrainRecheck: Equatable, Sendable {
        let prior: WarmPriorEmptyDrainFrontier
        let localEmptyCheckpointSequence: UInt64
        let acknowledgedToken: String
    }

    private static func durableEmptyDrainCheckpointSequence(local: UInt64, base: UInt64?) -> UInt64? {
        guard let base, local > 0, base <= UInt64(Int64.max),
              local <= UInt64(Int64.max) - base else { return nil }
        return base + local
    }

    /// Enqueued before SEND for a confirmed zero-range warm drain. The same
    /// serial queue owns subsequent burst commits; a read failure cannot block
    /// or authorize the existing BLE acknowledgement path.
    func readPriorEmptyDrainFrontier(deviceID: String, checkpointSequence: UInt64,
                                    completion: @escaping (WarmPriorEmptyDrainFrontier?) -> Void) {
        queue.async {
            let proof: WarmPriorEmptyDrainFrontier?
            do {
                // A real preceding commit must already have established this
                // writer's immutable base. Never initialize it from a read.
                if let base = self.checkpointBase,
                   let sequence = Self.durableEmptyDrainCheckpointSequence(local: checkpointSequence, base: base),
                   let frontier = try self.open().priorEmptyDrainFrontier(for: deviceID, checkpointSequence: sequence) {
                    proof = .init(localCheckpointSequence: checkpointSequence, checkpointBase: base, frontier: frontier)
                } else {
                    proof = nil
                }
            } catch {
                proof = nil
                BLEDiagnosticLog.shared.log("history prior durable frontier verification unavailable")
            }
            DispatchQueue.main.async { completion(proof) }
        }
    }

    /// Persist without loading the analysis window, especially in background.
    func persistRecordsReportingProgress(_ incoming: [V18Sample],
                                         checkpoint: HistoryDatabase.SyncCheckpoint? = nil,
                                         revisionBatches: [RevisionBatch] = [],
                                         stepEvidenceSource: String? = nil,
                                         emptyDrainDeviceID: String? = nil,
                                         emptyDrainRecheck: WarmEmptyDrainRecheck? = nil,
        completion: @escaping (Result<HistoryDatabase.CommitProgress, Error>) -> Void) {
        queue.async {
            let result = Result {
                var progress = try self.commit(incoming, token: nil, checkpoint: checkpoint,
                    revisionBatches: revisionBatches, stepEvidenceSource: stepEvidenceSource)
                if let deviceID = emptyDrainDeviceID {
                    // Query after the serial durable transaction, before the
                    // main-queue completion. No 72-hour window hydration.
                    do {
                        let database = try self.open()
                        if let emptyDrainRecheck {
                            // A supplied warm receipt must match the current
                            // exact acknowledged zero checkpoint, not some
                            // later positive checkpoint from another operation.
                            let prior = emptyDrainRecheck.prior
                            if prior.frontier.deviceID == deviceID,
                               self.checkpointBase == prior.checkpointBase,
                               Self.durableEmptyDrainCheckpointSequence(local: prior.localCheckpointSequence,
                                    base: self.checkpointBase) == prior.frontier.checkpointSequence,
                               emptyDrainRecheck.localEmptyCheckpointSequence > prior.localCheckpointSequence,
                               let sequence = Self.durableEmptyDrainCheckpointSequence(
                                    local: emptyDrainRecheck.localEmptyCheckpointSequence, base: self.checkpointBase) {
                                progress.verifiedEmptyDrainFrontierUnix = try database.reverifiedEmptyDrainFrontier(
                                    .init(prior: prior.frontier, emptyCheckpointSequence: sequence,
                                          acknowledgedToken: emptyDrainRecheck.acknowledgedToken))
                            }
                        } else {
                            progress.verifiedEmptyDrainFrontierUnix = try database.verifiedEmptyDrainFrontier(for: deviceID)
                        }
                    } catch {
                        // A failed diagnostic read must never certify freshness
                        // or misreport a successfully committed transaction.
                        BLEDiagnosticLog.shared.log("history durable frontier query failed: \(error.localizedDescription)")
                    }
                }
                return progress
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A chunk commit does not load the analysis window or launch new analysis.
    func persistChunk(_ incoming: [V18Sample], token: String,
                      completion: @escaping (Result<Int, Error>) -> Void) {
        persistChunkReportingProgress(incoming, token: token) { completion($0.map(\.changed)) }
    }

    func persistChunkReportingProgress(_ incoming: [V18Sample], token: String,
                                       checkpoint: HistoryDatabase.SyncCheckpoint? = nil,
                                       revisionBatches: [RevisionBatch] = [],
                                       stepEvidenceSource: String? = nil,
                                       completion: @escaping (Result<HistoryDatabase.CommitProgress, Error>) -> Void) {
        queue.async {
            let result = Result { try self.commit(incoming, token: token, checkpoint: checkpoint,
                revisionBatches: revisionBatches, stepEvidenceSource: stepEvidenceSource) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    enum BurstInput {
        case validated(HistoryBurstReceipt, frames: Set<Data>)
        case marker(device: String, link: UUID, end: Data)
    }

    func persistBurst(
        _ incoming: [V18Sample], token: String, checkpoint: HistoryDatabase.SyncCheckpoint,
        revisionBatches: [RevisionBatch], stepEvidenceSource: String? = nil, input: BurstInput,
        completion: @escaping (Result<HistoryDatabase.CommitProgress, Error>) -> Void
    ) {
        queue.async {
            let result = Result {
                let db = try self.open()
                let receipt: HistoryBurstReceipt
                let frames: Set<Data>
                let recoveredMarker: Bool
                switch input {
                case .validated(let validated, let v18Frames):
                    receipt = validated
                    frames = v18Frames
                    recoveredMarker = false
                case .marker(let device, let link, let end):
                    guard let pending = try db.pendingBurstReceipt(device: device, link: link, end: end),
                          let directory = self.captureDirectory,
                          try HistoricalCaptureRecovery.containsBurstReceipt(directory: directory, receipt: pending)
                    else {
                        // No verified burst. An empty retry must not replace
                        // the original pass's durable counts or gap evidence.
                        return try self.commit(incoming, token: nil, revisionBatches: revisionBatches,
                            stepEvidenceSource: stepEvidenceSource)
                    }
                    receipt = pending
                    frames = []
                    recoveredMarker = true
                }
                let candidates: Set<Data>
                // Only exact-phase gaps can use scanned captures. Mixed-phase
                // verification is restricted to the device's SQLite evidence.
                if receipt.gaps.values.contains(where: { $0.expectedArchiveUnix != nil }),
                   let directory = self.captureDirectory {
                    candidates = try HistoricalCaptureRecovery.sequenceCandidates(
                        directory: directory, inventory: db.allCaptureInventoryEntries(), receipt: receipt)
                } else {
                    candidates = []
                }
                return try self.commit(incoming, token: token, checkpoint: checkpoint, revisionBatches: revisionBatches,
                    burst: HistoryDatabase.BurstCommit(receipt: receipt, currentFrames: frames,
                                                       archiveCandidates: candidates, recoveredMarker: recoveredMarker),
                    stepEvidenceSource: stepEvidenceSource)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Inspect the existing personal archive without migration or creation.
    /// Decode one indexed row; the canonical hydration owns expensive reads.
    func inspectCanonicalProjectionTail(atOrBefore now: Int? = nil,
                                        completion: @escaping (Result<Int?, Error>) -> Void) {
        queue.async {
            let result: Result<Int?, Error> = Result {
                let attributes: [FileAttributeKey: Any]
                do {
                    attributes = try FileManager.default.attributesOfItem(atPath: self.databaseURL.path)
                } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                    (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                    return nil
                }
                guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
                    throw HistoryDatabase.Failure(message: "Retained history is not a regular database file.")
                }
                let db = try HistoryDatabase(url: self.databaseURL, readOnly: true)
                let reference = now ?? Int(Date().timeIntervalSince1970)
                do {
                    return try db.verifiedCanonicalProjectionTail(atOrBefore: reference)
                } catch {
                    // Keep the existing failure/admission outcome. This read is
                    // diagnostic only, not the next canonical or BLE frontier.
                    if let eligibility = try? db.retainedTimestampEligibility(atOrBefore: reference),
                       eligibility.outsidePlausibleRange > 0 || eligibility.beyondReference > 0 {
                        BLEDiagnosticLog.shared.log("history projection timestamp_unverified outsidePlausible=\(eligibility.outsidePlausibleRange) beyondReference=\(eligibility.beyondReference) hasTimestampEligibleKeys=\(eligibility.newestEligibleUnix != nil)")
                    }
                    throw error
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func samples(from start: Int, through end: Int,
                 completion: @escaping (Result<[V18Sample], Error>) -> Void) {
        queue.async {
            let result = Result { try self.open().samples(from: start, through: end) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func persistLiveRR(_ records: [LiveRRRecord], completion: @escaping (Result<Int, Error>) -> Void) {
        queue.async {
            let result = Result { try self.commitLiveRR(records) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func registerCaptureSource(filename: String, source: String, confidence: String = "explicit_runtime") {
        guard HistoryDatabase.isValidCaptureFilename(filename),
              HistoryDatabase.isValidCaptureSource(source) else { return }
        queue.async {
            if !self.pendingCaptureRegistrations.contains(where: {
                $0.filename == filename && $0.source == source && $0.confidence == confidence
            }) {
                self.pendingCaptureRegistrations.append(
                    PendingCaptureRegistration(filename: filename, source: source, confidence: confidence)
                )
            }
            self.flushPendingCaptureMetadata(using: nil)
        }
    }

    func checkpointCaptureFileMetadata(
        url: URL,
        source: String,
        fileSize: Int64,
        modifiedUnix: Double,
        status: String
    ) {
        let filename = url.lastPathComponent
        guard HistoryDatabase.isValidCaptureFilename(filename),
              HistoryDatabase.isValidCaptureSource(source),
              fileSize > 0, modifiedUnix.isFinite, modifiedUnix > 0 else { return }
        queue.async {
            self.pendingCaptureCheckpoints.removeAll { $0.filename == filename && $0.source == source }
            self.pendingCaptureCheckpoints.append(
                PendingCaptureCheckpoint(
                    url: url,
                    filename: filename,
                    source: source,
                    fileSize: fileSize,
                    modifiedUnix: modifiedUnix,
                    status: status
                )
            )
            self.flushPendingCaptureMetadata(using: nil)
        }
    }

    private func rememberBackupCaptureIssue(using database: HistoryDatabase, filename: String,
                                            source: String, kind: HistoryDatabase.BackupCaptureMetadataKind,
                                            requiredPrefixBytes: Int64 = 0,
                                            anchors: [HistoryDatabase.BackupCapturePrefixAnchor] = [],
                                            failure: HistoryDatabase.BackupCaptureMetadataFailure) {
        do {
            try database.recordBackupCaptureMetadataIssue(filename: filename, source: source, kind: kind,
                requiredPrefixBytes: requiredPrefixBytes, anchors: anchors, failure: failure)
        } catch {
            // Cannot assert that an unresolved intent is durable. Keep this
            // process fail-closed for backup; never interrupt raw ingestion.
            backupCaptureMetadataJournalUncertain = true
            BLEDiagnosticLog.shared.log("backup capture metadata receipt deferred")
        }
    }

    private func resolveBackupCaptureIssue(using database: HistoryDatabase, filename: String,
                                           source: String, kind: HistoryDatabase.BackupCaptureMetadataKind,
                                           file: URL? = nil, verifiedPrefixBytes: Int64 = 0,
                                           verifiedPrefixSha256: String? = nil,
                                           verifiedPriorBytes: Int64 = 0,
                                           verifiedPriorSha256: String? = nil) {
        do {
            guard let receipt = try database.backupCaptureMetadataIssue(filename: filename, kind: kind),
                  !receipt.issue.requiresReview,
                  receipt.issue.sourceDigest == HistoryDatabase.backupCaptureDigest(source),
                  let entry = try database.captureInventoryEntry(filename: filename),
                  entry.source == source,
                  BackupCaptureVerification.trustedConfidences.contains(entry.sourceConfidence) else { return }
            if kind == .checkpoint {
                guard let file, verifiedPrefixBytes >= receipt.issue.requiredPrefixBytes,
                      entry.prefixBytes == verifiedPrefixBytes,
                      let verifiedPrefixSha256, entry.prefixSha256 == verifiedPrefixSha256 else { return }
                // A larger successful checkpoint does not on its own prove an
                // earlier failed intent's exact prefix. Validate every stored
                // bounded anchor against the actual file before clearing.
                for anchor in receipt.issue.anchors {
                    guard anchor.bytes <= verifiedPrefixBytes else { return }
                    // The successful checkpoint already hashed these exact two
                    // ranges. Reuse only a byte-for-byte identical digest; any
                    // other retained anchor still requires full verification.
                    if anchor.bytes == verifiedPrefixBytes {
                        guard anchor.digest == verifiedPrefixSha256 else { return }
                    } else if verifiedPriorBytes > 0 && anchor.bytes == verifiedPriorBytes {
                        guard anchor.digest == verifiedPriorSha256 else { return }
                    } else {
                        _ = try HistoryDatabase.verifiedPrefixSnapshot(of: file,
                            expectedPriorBytes: anchor.bytes, expectedPriorSha256: anchor.digest,
                            targetPrefixBytes: anchor.bytes)
                    }
                }
            }
            try database.clearVerifiedBackupCaptureMetadataIssue(filename: filename, source: source, kind: kind,
                receipt: receipt, verifiedPrefixBytes: verifiedPrefixBytes, verifiedPrefixSha256: verifiedPrefixSha256)
        } catch {
            backupCaptureMetadataJournalUncertain = true
            BLEDiagnosticLog.shared.log("backup capture metadata receipt remains unverified")
        }
    }

    private func flushPendingCaptureMetadata(using existingDatabase: HistoryDatabase?) {
        guard !pendingCaptureRegistrations.isEmpty || !pendingCaptureCheckpoints.isEmpty else { return }
        let opened: HistoryDatabase
        if let existingDatabase {
            opened = existingDatabase
        } else {
            do {
                opened = try open()
            } catch {
                BLEDiagnosticLog.shared.log("capture metadata flush deferred: \(error.localizedDescription)")
                return
            }
        }

        while !pendingCaptureRegistrations.isEmpty {
            let item = pendingCaptureRegistrations[0]
            do {
                try opened.registerCaptureSource(
                    filename: item.filename,
                    source: item.source,
                    confidence: item.confidence
                )
                pendingCaptureRegistrations.removeFirst()
                resolveBackupCaptureIssue(using: opened, filename: item.filename, source: item.source, kind: .registration)
            } catch {
                let message = error.localizedDescription
                BLEDiagnosticLog.shared.log("capture source registration error file=\(item.filename): \(message)")
                let rejected = message.contains("Conflicting capture source") || message.contains("Invalid capture")
                rememberBackupCaptureIssue(using: opened, filename: item.filename, source: item.source,
                    kind: .registration, failure: rejected ? .rejectedSource : .retryable)
                if rejected {
                    pendingCaptureRegistrations.removeFirst()
                    hydrationLock.lock()
                    _captureSourceConflictCount += 1
                    hydrationLock.unlock()
                } else {
                    break
                }
            }
        }

        while !pendingCaptureCheckpoints.isEmpty {
            let item = pendingCaptureCheckpoints[0]
            var anchors: [HistoryDatabase.BackupCapturePrefixAnchor] = []
            do {
                let existing = try opened.captureInventoryEntry(filename: item.filename)
                let expectedPriorBytes = existing?.prefixBytes ?? 0
                let expectedPriorSha = existing?.prefixSha256
                if expectedPriorBytes > 0, let expectedPriorSha {
                    anchors.append(.init(bytes: expectedPriorBytes, digest: expectedPriorSha))
                }
                let snapshot = try HistoryDatabase.verifiedPrefixSnapshot(
                    of: item.url,
                    expectedPriorBytes: expectedPriorBytes,
                    expectedPriorSha256: expectedPriorSha,
                    targetPrefixBytes: item.fileSize
                )
                if let digest = snapshot.prefixSha256 {
                    anchors.append(.init(bytes: snapshot.prefixBytes, digest: digest))
                }
                try opened.checkpointCaptureFileMetadata(
                    filename: item.filename,
                    source: item.source,
                    fileSize: snapshot.fileSize,
                    modifiedUnix: item.modifiedUnix,
                    prefixBytes: snapshot.prefixBytes,
                    prefixSha256: snapshot.prefixSha256,
                    status: item.status,
                    priorPrefixVerified: true
                )
                pendingCaptureCheckpoints.removeFirst()
                resolveBackupCaptureIssue(using: opened, filename: item.filename, source: item.source, kind: .registration)
                resolveBackupCaptureIssue(using: opened, filename: item.filename, source: item.source, kind: .checkpoint,
                    file: item.url, verifiedPrefixBytes: snapshot.prefixBytes,
                    verifiedPrefixSha256: snapshot.prefixSha256, verifiedPriorBytes: expectedPriorBytes,
                    verifiedPriorSha256: expectedPriorSha)
            } catch {
                let message = error.localizedDescription
                BLEDiagnosticLog.shared.log("capture checkpoint metadata error file=\(item.filename): \(message)")
                let sourceConflict = message.contains("Conflicting capture source")
                let rejected = sourceConflict
                    || message.contains("shrunk")
                    || message.contains("Invalid capture")
                    || message.contains("mismatch")
                    || message.contains("replaced")
                    || message.contains("truncated")
                    || message.contains("Prefix")
                    || message.contains("prefix")
                rememberBackupCaptureIssue(using: opened, filename: item.filename, source: item.source,
                    kind: .checkpoint, requiredPrefixBytes: item.fileSize, anchors: anchors,
                    failure: sourceConflict ? .rejectedSource : (rejected ? .rejectedPrefix : .retryable))
                if rejected {
                    pendingCaptureCheckpoints.removeFirst()
                    if sourceConflict {
                        hydrationLock.lock()
                        _captureSourceConflictCount += 1
                        hydrationLock.unlock()
                    }
                } else {
                    break
                }
            }
        }
    }

    func ownerLegacyBackfillProgress(
        source: String,
        completion: @escaping (Result<HistoryDatabase.OwnerLegacyBackfillProgress, Error>) -> Void
    ) {
        queue.async(qos: .utility) {
            let result = Result { try self.open().ownerLegacyBackfillProgress(source: source) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func registerOwnerConfirmedLegacyCaptures(
        directory: URL, source: String, cutoff: Date,
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        queue.async(qos: .utility) {
            let result = Result {
                try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
                    directory: directory, database: self.open(), source: source, cutoff: cutoff)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Runs one bounded, serialized capture-recovery slice on the single SQLite writer
    /// queue to prevent dual-connection WAL contention with live BLE ingestion.
    func replayCapturesSlice(
        directory: URL,
        budget: HistoricalCaptureRecovery.ReplayBudget,
        scope: HistoricalCaptureRecovery.ReplayScope = .all,
        shouldContinue: @escaping () -> Bool,
        completion: @escaping (Result<HistoricalCaptureRecovery.ReplayAudit, Error>) -> Void
    ) {
        queue.async(qos: .utility) {
            let result = Result {
                let db = try self.open()
                self.flushPendingCaptureMetadata(using: db)
                let audit = try HistoricalCaptureRecovery.replayIntoAudited(
                    directory: directory,
                    database: db,
                    budget: budget,
                    scope: scope,
                    rebuildOpticalBeforeReturn: false,
                    adaptiveBatching: budget.maxWallTimeSeconds >= 0.75,
                    sourceResolver: { CaptureSourceRegistry.source(for: $0, database: db) },
                    shouldContinue: shouldContinue
                )
                if audit.recoveredSamples > 0 {
                    self.hydratedWindow = nil
                    self.earliestHydrationChange = nil
                    self.notifyDurableStepEvidence()
                }
                if !audit.opticalDirtySources.isEmpty {
                    for src in audit.opticalDirtySources {
                        self.pendingOpticalRebuildSources.insert(src)
                    }
                    self.scheduleCoalescedOpticalBurstRebuild()
                }
                return audit
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Persist CRC-validated Gen5 historical revision frames (`V16/V17/V20/V21/V22/V26`, etc.)
    /// into SQLite `revision_evidence` without dropping records across incremental drains.
    func persistRevisionEvidence(source: String,
                                 frames: [[UInt8]],
                                 completion: @escaping (Result<Int, Error>) -> Void) {
        guard !frames.isEmpty else {
            DispatchQueue.main.async { completion(.success(0)) }
            return
        }
        queue.async {
            let result = Result {
                try self.open().commitRevisionEvidenceBatched(source: source, frames: frames)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    struct RevisionEvidenceSnapshotResult {
        let counts: [UInt8: Int]
        let recentFrames: [[UInt8]]
        let opticalV26Bursts: [V26RespiratoryEvidence.Candidate]
        let opticalV20Bursts: [V20OpticalRespiratoryEvidence.Candidate]
        var imuSecondSummaries: [PhysiologicalFeatureProvider.V21SecondSummary] = []
        var imuBackfillPending = false
    }

    /// Load durable counts, bounded chronological or exact-window frames, AND full-night bounded
    /// optical respiratory bursts strictly scoped to one concrete device identity.
    func revisionEvidenceWithOpticalBursts(
        source: String,
        revisions: [UInt8] = [16, 17, 20, 21, 22, 26],
        limitPerRevision: Int = 64,
        windowStartUnix: Int64? = nil,
        windowEndUnixExclusive: Int64? = nil,
        burstLimit: Int = 2048,
        shouldContinue: @escaping () -> Bool = { true },
        completion: @escaping (Result<RevisionEvidenceSnapshotResult, Error>) -> Void
    ) {
        guard !source.isEmpty else {
            DispatchQueue.main.async {
                completion(.success(RevisionEvidenceSnapshotResult(counts: [:], recentFrames: [], opticalV26Bursts: [], opticalV20Bursts: [])))
            }
            return
        }
        queue.async {
            let result = Result {
                let keepReading = { self.allowsOpticalMaintenance && shouldContinue() }
                guard keepReading() else { throw CancellationError() }
                let db = try self.open()
                guard keepReading() else { throw CancellationError() }
                if let ensured = try db.ensureOpticalRespiratoryBurstsCurrent(
                    source: source, shouldContinue: keepReading
                ) {
                    if ensured.didRebuildFromRaw {
                        self.streamingV26RespBySource[source] = ensured.v26
                        self.streamingV20RespBySource[source] = ensured.v20
                        self.streamingV26LastUnixBySource[source] = try db.revisionEvidenceLatest(source: source, revision: 26).map { UInt32(max(0, $0)) }
                        self.streamingV20LastUnixBySource[source] = try db.revisionEvidenceLatest(source: source, revision: 20).map { UInt32(max(0, $0)) }
                    }
                }
                self.pendingOpticalRebuildSources.remove(source)
                self.lastOpticalRebuildErrorBySource.removeValue(forKey: source)
                let counts = try db.revisionEvidenceCounts(source: source)
                let frames: [[UInt8]]
                if let start = windowStartUnix, let end = windowEndUnixExclusive, end > start {
                    frames = try db.revisionFramesInWindow(
                        source: source,
                        revisions: revisions,
                        startUnix: start,
                        endUnixExclusive: end,
                        maxFramesPerRevision: limitPerRevision,
                        shouldContinue: keepReading
                    )
                } else if limitPerRevision > 512,
                          let newest = try db.latestRevisionEpoch(source: source, revisions: revisions) {
                    let horizon = Int64(PhysiologicalFeatureProvider.maxRetainedSeconds)
                    let start = max(0, newest - horizon)
                    frames = try db.revisionFramesInWindow(
                        source: source,
                        revisions: revisions,
                        startUnix: start,
                        endUnixExclusive: newest + 1,
                        maxFramesPerRevision: limitPerRevision,
                        shouldContinue: keepReading
                    )
                } else {
                    frames = try db.latestRevisionFrames(source: source, revisions: revisions,
                        limitPerRevision: limitPerRevision, shouldContinue: keepReading)
                }
                guard keepReading() else { throw CancellationError() }
                let bursts = try db.opticalRespiratoryBursts(source: source, limitPerRevision: burstLimit)
                let imuSummaries = try db.imuSecondSummaries(source: source, shouldContinue: keepReading)
                guard keepReading() else { throw CancellationError() }
                let imuBackfillPending = try db.imuSummaryBackfillPending(source: source)
                return RevisionEvidenceSnapshotResult(
                    counts: counts,
                    recentFrames: frames,
                    opticalV26Bursts: bursts.v26,
                    opticalV20Bursts: bursts.v20,
                    imuSecondSummaries: imuSummaries,
                    imuBackfillPending: imuBackfillPending
                )
            }
            if case .failure(let error) = result {
                if !(error is CancellationError) { self.lastOpticalRebuildErrorBySource[source] = error }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Load durable counts and a bounded chronological tail of historical revision frames
    /// strictly scoped to one concrete device identity.
    func revisionEvidenceSnapshot(source: String,
                                  revisions: [UInt8] = [16, 17, 20, 21, 22, 26],
                                  limitPerRevision: Int = 64,
                                  completion: @escaping (Result<(counts: [UInt8: Int], recentFrames: [[UInt8]]), Error>) -> Void) {
        guard !source.isEmpty else {
            DispatchQueue.main.async { completion(.success((counts: [:], recentFrames: []))) }
            return
        }
        queue.async {
            let result = Result {
                let db = try self.open()
                let counts = try db.revisionEvidenceCounts(source: source)
                let frames = try db.latestRevisionFrames(source: source, revisions: revisions, limitPerRevision: limitPerRevision)
                return (counts: counts, recentFrames: frames)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    /// Wait for submitted RR work without opening the database just for a no-op.
    func waitForLiveRRWrites(completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: completion) }
    }

    func importLegacyLiveRR(_ samples: [LiveSample], completion: @escaping (Result<Int, Error>) -> Void) {
        importLegacyLiveRR(.samples(samples), completion: completion)
    }

    func importLegacyLiveRR(_ input: LegacyLiveRRInput, completion: @escaping (Result<Int, Error>) -> Void) {
        queue.async {
            self.pendingLegacyLiveRR = input
            let result = Result { try self.commitLiveRR([]) }
            DispatchQueue.main.async { completion(result) }
        }
    }
    private func notifyDurableStepEvidence() {
        guard let onStepEvidenceCommitted else { return }
        DispatchQueue.main.async(execute: onStepEvidenceCommitted)
    }

    private func flushArchiveWork() throws -> Int {
        _ = try commit([], token: nil)
        let liveCount = try commitLiveRR([])
        flushPendingCaptureMetadata(using: nil)
        try drainPendingOpticalBurstRebuilds(throwingOnFailure: true)
        return liveCount
    }

    func flush(completion: @escaping (Result<Int, Error>) -> Void) {
        queue.async {
            let result = Result { try self.flushArchiveWork() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    struct BackupMetadataOutcome {
        let pendingRegistrations: Int
        let pendingCheckpoints: Int
        let retryableReceipts: Int
        let rejectedReceipts: Int
        let journalUncertain: Bool

        var failure: BackupCaptureVerification.Reason? {
            if journalUncertain { return .metadataJournalUnavailable }
            if rejectedReceipts > 0 { return .metadataRejected }
            if pendingRegistrations > 0 || pendingCheckpoints > 0 || retryableReceipts > 0 {
                return .metadataPending
            }
            return nil
        }
    }

    /// Stronger backup-only fence. Never change the best-effort raw writer or ACK
    /// path on a provenance rejection. An incomplete proof cannot publish a full
    /// manual backup; copied archive verification follows on the export worker.
    func flushForBackup(completion: @escaping (Result<BackupCaptureVerification, Error>) -> Void) {
        queue.async(qos: .utility) {
            let result = Result {
                _ = try self.flushArchiveWork()
                let opened = try self.open()
                let receipts = try opened.backupCaptureMetadataIssueSummary()
                let outcome = BackupMetadataOutcome(
                    pendingRegistrations: self.pendingCaptureRegistrations.count,
                    pendingCheckpoints: self.pendingCaptureCheckpoints.count,
                    retryableReceipts: receipts.retryable, rejectedReceipts: receipts.rejected,
                    journalUncertain: self.backupCaptureMetadataJournalUncertain)
                if let failure = outcome.failure {
                    throw BackupCaptureVerification.Failure(reason: failure)
                }
                return try BackupCaptureVerification.prepare(
                    directory: self.captureDirectory, database: opened,
                    registry: CaptureSourceRegistry.snapshot())
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Current metadata candidate only. Does not open or flush, read raw
    /// captures, change registry, claim backup success, or authorize repair.
    struct BackupRecoveryCurrentObservation: Equatable, Sendable {
        let database: HistoryDatabase.RecoveryDatabaseObservation
        let registry: CaptureSourceRegistry.RecoveryObservation
    }
    func observeBackupRecoveryCurrent(filename: String,
        expected: BackupRecoveryCurrentObservation? = nil,
        isolatedDefaultsSuite: String? = nil,
        cancellation: BackupRecoveryReadCancellation,
        completion: @escaping (Result<BackupRecoveryCurrentObservation, BackupRecoveryReadHold>) -> Void) {
        queue.async(qos:.utility) {
            let result: Result<BackupRecoveryCurrentObservation,BackupRecoveryReadHold>
            do {
                guard !cancellation.isCancelled else { throw BackupRecoveryReadHold.cancelled }
                guard let database = self.database else { throw BackupRecoveryReadHold.archiveUnavailable }
                guard !self.backupCaptureMetadataJournalUncertain,
                      self.pendingCaptureRegistrations.isEmpty, self.pendingCaptureCheckpoints.isEmpty else {
                    throw BackupRecoveryReadHold.pendingMetadata
                }
                let defaults: UserDefaults
                if let isolatedDefaultsSuite {
                    guard let suite = UserDefaults(suiteName:isolatedDefaultsSuite) else { throw BackupRecoveryReadHold.registryUnavailable }
                    defaults = suite
                } else { defaults = .standard }
                let before = try CaptureSourceRegistry.observeRecoveryMapping(filename:filename,defaults:defaults,cancellation:cancellation)
                let row = try database.observeBackupRecoveryCurrentRow(filename:filename,cancellation:cancellation)
                let after = try CaptureSourceRegistry.observeRecoveryMapping(filename:filename,defaults:defaults,cancellation:cancellation)
                guard !cancellation.isCancelled else { throw BackupRecoveryReadHold.cancelled }
                guard self.database === database, before == after else { throw BackupRecoveryReadHold.changed }
                guard let source = row.row.source, before.agrees(with:source) else { throw BackupRecoveryReadHold.registryConflict }
                let observation = BackupRecoveryCurrentObservation(database:row, registry:after)
                guard expected == nil || expected == observation else { throw BackupRecoveryReadHold.changed }
                result = .success(observation)
            } catch let hold as BackupRecoveryReadHold {
                result = .failure(hold)
            } catch {
                result = .failure(.archiveUnavailable)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Narrow async adapter: immutable directory and only read-only serialized
    /// operations may cross executors. No access to writer mutation methods.
    final class BackupRecoveryPreviewReader: @unchecked Sendable {
        private let writer: HistoricalArchiveWriter
        let captureDirectory: URL
        fileprivate init(writer: HistoricalArchiveWriter, captureDirectory: URL) {
            self.writer=writer; self.captureDirectory=captureDirectory
        }
        func firstCandidate(cancellation: BackupRecoveryReadCancellation) async throws -> String? {
            try await withCheckedThrowingContinuation { continuation in
                writer.queue.async(qos:.utility) {
                    do {
                        guard !cancellation.isCancelled else { throw BackupRecoveryReadHold.cancelled }
                        guard let database=self.writer.database else { throw BackupRecoveryReadHold.archiveUnavailable }
                        guard !self.writer.backupCaptureMetadataJournalUncertain,
                              self.writer.pendingCaptureRegistrations.isEmpty,
                              self.writer.pendingCaptureCheckpoints.isEmpty else { throw BackupRecoveryReadHold.pendingMetadata }
                        let selected=try database.firstBackupRecoveryCandidate(cancellation:cancellation)
                        guard self.writer.database === database, !cancellation.isCancelled else {
                            throw BackupRecoveryReadHold.changed
                        }
                        continuation.resume(returning:selected)
                    } catch { continuation.resume(throwing:error) }
                }
            }
        }
        func observe(filename: String, expected: BackupRecoveryCurrentObservation? = nil,
                     isolatedDefaultsSuite: String? = nil, cancellation: BackupRecoveryReadCancellation)
            async throws -> BackupRecoveryCurrentObservation {
            try await withCheckedThrowingContinuation { continuation in
                writer.observeBackupRecoveryCurrent(filename:filename,expected:expected,
                    isolatedDefaultsSuite:isolatedDefaultsSuite,cancellation:cancellation) { result in
                    switch result {
                    case .success(let observation): continuation.resume(returning:observation)
                    case .failure(let hold): continuation.resume(throwing:hold)
                    }
                }
            }
        }
    }
    func backupRecoveryPreviewReader() -> BackupRecoveryPreviewReader? {
        guard let captureDirectory else { return nil }
        return BackupRecoveryPreviewReader(writer:self,captureDirectory:captureDirectory)
    }

    private func scheduleCoalescedOpticalBurstRebuild() {
        guard allowsOpticalMaintenance, !pendingOpticalRebuildSources.isEmpty,
              scheduledOpticalRebuildWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledOpticalRebuildWorkItem = nil
            try? self.drainPendingOpticalBurstRebuilds(throwingOnFailure: false)
        }
        scheduledOpticalRebuildWorkItem = work
        queue.asyncAfter(deadline: .now() + .milliseconds(25), execute: work)
    }

    private func drainPendingOpticalBurstRebuilds(throwingOnFailure: Bool) throws {
        scheduledOpticalRebuildWorkItem?.cancel()
        scheduledOpticalRebuildWorkItem = nil
        let sources = pendingOpticalRebuildSources.sorted()
        guard allowsOpticalMaintenance, !sources.isEmpty else { return }
        let opened = try open()
        var firstError: Error?
        for source in sources {
            do {
                if let ensured = try opened.ensureOpticalRespiratoryBurstsCurrent(
                    source: source, shouldContinue: { self.allowsOpticalMaintenance }
                ) {
                    if ensured.didRebuildFromRaw {
                        streamingV26RespBySource[source] = ensured.v26
                        streamingV20RespBySource[source] = ensured.v20
                        streamingV26LastUnixBySource[source] = try opened.revisionEvidenceLatest(source: source, revision: 26).map { UInt32(max(0, $0)) }
                        streamingV20LastUnixBySource[source] = try opened.revisionEvidenceLatest(source: source, revision: 20).map { UInt32(max(0, $0)) }
                    }
                }
                pendingOpticalRebuildSources.remove(source)
                lastOpticalRebuildErrorBySource.removeValue(forKey: source)
            } catch is CancellationError {
                return
            } catch {
                BLEDiagnosticLog.shared.log("coalesced optical burst rebuild failed source=\(source) error=\(error.localizedDescription)")
                lastOpticalRebuildErrorBySource[source] = error
                if firstError == nil { firstError = error }
            }
        }
        if throwingOnFailure, let firstError {
            throw firstError
        }
    }
    private func commitLiveRR(_ records: [LiveRRRecord]) throws -> Int {
        for record in records { pendingLiveRR[record.id] = record }
        if liveRRBacklog.note(pendingLiveRR.count) {
            BLEDiagnosticLog.shared.log("archiveBacklog kind=liveRR rows=\(pendingLiveRR.count)")
        }
        do {
            let opened = try open()
            if let legacy = pendingLegacyLiveRR {
                liveRRCount = try opened.migrateLegacyLiveRR(legacy)
                if case .encoded(let data) = legacy {
                    try SleepRecoveryVault.preserve(data, key: "strap.live.rr.samples.v1",
                        directory: databaseURL.deletingLastPathComponent().appendingPathComponent("sleep-recovery", isDirectory: true))
                }
                pendingLegacyLiveRR = nil
            }
            let inserted = try opened.commitLiveRR(pendingLiveRR.values)
            // Keep small reusable allocations, release high-water storage
            // only after the transaction succeeds.
            pendingLiveRR.removeAll(keepingCapacity: pendingLiveRR.count < 1024)
            liveRRBacklog.reset()
            let recovered = liveRRRetryNeedsReplay ? try liveRRRetrySpool.replay(into: opened) : 0
            liveRRRetryNeedsReplay = false
            let count = try liveRRCount.map { $0 + inserted + recovered } ?? opened.liveRRCount()
            liveRRCount = count
            return count
        } catch {
            // A failed main transaction is not a reason to discard notifications.
            // Spill bounded immutable segments when the filesystem is writable.
            // A successfully published/synchronized segment owns those rows;
            // all unspilled rows remain in the original retry dictionary.
            liveRRRetryNeedsReplay = true
            do {
                let spilled = try liveRRRetrySpool.spill(&pendingLiveRR)
                if spilled > 0 {
                    BLEDiagnosticLog.shared.log("liveRRRetrySpool retained rows=\(spilled)")
                }
                if pendingLiveRR.isEmpty {
                    pendingLiveRR.removeAll(keepingCapacity: false)
                    liveRRBacklog.reset()
                }
            } catch {
                BLEDiagnosticLog.shared.log("liveRRRetrySpool write failed; rows still in RAM=\(pendingLiveRR.count)")
            }
            database = nil; liveRRCount = nil
            throw error
        }
    }

    private func open() throws -> HistoryDatabase {
        if let database { return database }
        hydratedWindow = nil
        earliestHydrationChange = nil
        // An interrupted rebuild or promotion must finish before any normal
        // write, even if the file on disk happens to open.
        if HistoryCorruptionRecovery.isPending(databaseURL) {
            return try recoverAndReopen(cause: nil)
        }
        do {
            let opened = try HistoryDatabase(url: databaseURL)
            try opened.migrateLegacyJSON(at: legacyURL)
            database = opened
            return opened
        } catch {
            return try recoverAndReopen(cause: error)
        }
    }

    private func recoverAndReopen(cause: Error?) throws -> HistoryDatabase {
        do {
            let captures = captureDirectory
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                    .appendingPathComponent("captures", isDirectory: true)
            let legacy = legacyURL
            // Immutable COW snapshot of the retry dictionary; SQLite consumes
            // its values directly without a second materialized row array.
            let pendingLiveSnapshot = pendingLiveRR.values
            let legacyLiveSnapshot = pendingLegacyLiveRR
            var captureAudit = HistoricalCaptureRecovery.ReplayAudit(
                completed: captures == nil,
                recoveredSamples: 0,
                recoveredRevisionFrames: 0,
                skippedUntaggedRevisionFiles: [],
                partialCaptureFiles: [],
                internalGapCount: 0,
                internalGapSeconds: 0
            )
            var restoredLiveRR = 0
            var salvage = HistoryCorruptionRecovery.Salvage()
            // Preserves the database and WAL pair, salvages readable rows and
            // promotes atomically. Every phase is resumable; any failure throws
            // and leaves the original for the next attempt.
            let outcome = try HistoryCorruptionRecovery.recover(
                databaseURL: databaseURL,
                report: { salvage = $0 },
                additionalRecovery: { staged in
                    if let captures {
                        captureAudit = try HistoricalCaptureRecovery.replayIntoAudited(
                            directory: captures,
                            database: staged,
                            sourceResolver: { CaptureSourceRegistry.source(for: $0, database: staged) }
                        )
                    }
                    try staged.migrateLegacyJSON(at: legacy)
                    if let legacyLiveSnapshot {
                        restoredLiveRR += try staged.migrateLegacyLiveRR(legacyLiveSnapshot)
                    }
                    if !pendingLiveSnapshot.isEmpty {
                        restoredLiveRR += try staged.commitLiveRR(pendingLiveSnapshot)
                    }
                    try staged.clearDerivedAnalysisCachesOnly()
                }
            )
            var quarantinedWasPopulatedEmptyRecovery = false
            var recoveredDatabaseRequiresCompletenessReview = false
            if case .recovered(let quarantinedURL, let restoredRows) = outcome {
                // The salvage path does not yet restore every evidence/metadata table.
                // Retaining a quarantine copy is not proof of complete active history.
                recoveredDatabaseRequiresCompletenessReview = true
                let qSize = (try? FileManager.default.attributesOfItem(atPath: quarantinedURL.path)[.size] as? NSNumber)?.intValue ?? 0
                if qSize > 16_384 && restoredRows == 0 && restoredLiveRR == 0 && captureAudit.recoveredRevisionFrames == 0 {
                    quarantinedWasPopulatedEmptyRecovery = true
                }
            }
            let incomplete = !captureAudit.completed
                || !captureAudit.skippedUntaggedRevisionFiles.isEmpty
                || !captureAudit.partialCaptureFiles.isEmpty
                || quarantinedWasPopulatedEmptyRecovery
                || recoveredDatabaseRequiresCompletenessReview
                || !salvage.complete
            let incompleteReason: String? = {
                var reasons: [String] = []
                if !captureAudit.completed { reasons.append("replay interrupted") }
                if !captureAudit.partialCaptureFiles.isEmpty {
                    reasons.append("partial captures (\(captureAudit.partialCaptureFiles.count))")
                }
                if !captureAudit.skippedUntaggedRevisionFiles.isEmpty {
                    reasons.append("untagged revision captures (\(captureAudit.skippedUntaggedRevisionFiles.count))")
                }
                if quarantinedWasPopulatedEmptyRecovery {
                    reasons.append("corrupt populated database quarantined with zero local capture rows restored")
                }
                if !salvage.complete {
                    reasons.append("salvage unreadable rows (\(salvage.unreadableRows)), sources (\(salvage.unreadableSources))")
                }
                if recoveredDatabaseRequiresCompletenessReview {
                    reasons.append("quarantined evidence retained; complete history and evidence restoration unverified")
                }
                return reasons.isEmpty ? nil : reasons.joined(separator: "; ")
            }()
            let auditReport = RecoveryAuditReport(
                outcome: outcome,
                recoveredSamples: captureAudit.recoveredSamples,
                recoveredRevisionFrames: captureAudit.recoveredRevisionFrames,
                recoveredLiveRR: restoredLiveRR,
                skippedUntaggedFiles: captureAudit.skippedUntaggedRevisionFiles,
                partialCaptureFiles: captureAudit.partialCaptureFiles,
                internalGapCount: captureAudit.internalGapCount,
                incomplete: incomplete,
                reason: incompleteReason
            )
            hydrationLock.lock()
            _lastRecoveryOutcome = outcome
            _lastRecoveryAudit = auditReport
            hydrationLock.unlock()
            switch outcome {
            case .recovered(let quarantinedURL, let restoredRows):
                BLEDiagnosticLog.shared.log("history sqlite corrupted; quarantined=\(quarantinedURL.lastPathComponent) restoredRows=\(restoredRows) incomplete=\(incomplete)")
                let reopened = try HistoryDatabase(url: databaseURL)
                database = reopened
                liveRRRetryNeedsReplay = true
                liveRRCount = nil
                return reopened
            case .transientLockPreserved, .healthy:
                if let cause { throw cause }
                let reopened = try HistoryDatabase(url: databaseURL)
                try reopened.migrateLegacyJSON(at: legacyURL)
                database = reopened
                return reopened
            case .authorityBlocked:
                // Recovery normally throws this failure; even if an audit
                // classification is returned in future, never reopen it.
                throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery authority is unverified")
            }
        } catch let error as HistoryCorruptionRecovery.AuthorityBlocked {
            // No stage was promoted. Expose the failed recovery itself rather
            // than leaving a nil or stale successful audit. Staged rows and
            // replay attempts are not recovered active-archive rows.
            let audit = RecoveryAuditReport(outcome: .authorityBlocked,
                recoveredSamples: 0, recoveredRevisionFrames: 0, recoveredLiveRR: 0,
                skippedUntaggedFiles: [], partialCaptureFiles: [], internalGapCount: 0,
                incomplete: true, reason: error.errorDescription)
            hydrationLock.lock()
            _lastRecoveryOutcome = .authorityBlocked
            _lastRecoveryAudit = audit
            hydrationLock.unlock()
            BLEDiagnosticLog.shared.log("history database recovery authority blocked; no promotion verified; incomplete=true")
            throw error
        }
    }

    private func commit(_ incoming: [V18Sample], token: String?,
                        checkpoint: HistoryDatabase.SyncCheckpoint? = nil,
                        revisionBatches: [RevisionBatch] = [],
                        burst: HistoryDatabase.BurstCommit? = nil,
                        stepEvidenceSource: String? = nil) throws -> HistoryDatabase.CommitProgress {
        for sample in incoming {
            // Retain the actual admission owner even for an old replay.
            // SQLite decides whether a receipt already exists or its
            // timestamp is within the bounded new-receipt horizon.
            let admitted = DurableStepObservation.admitted(sample, source: stepEvidenceSource)
            pendingStepEvidence[sample.unix] =
                pendingStepEvidence[sample.unix].map { $0.merging(admitted) } ?? admitted
            if let old = pending[sample.unix], !HistoricalRecordSelection.prefers(sample, over: old) { continue }
            pending[sample.unix] = sample
        }
        for batch in revisionBatches where !batch.source.isEmpty && !batch.frames.isEmpty {
            for frame in batch.frames where pendingRevisionKeys[batch.source, default: []].insert(frame).inserted {
                pendingRevisions[batch.source, default: []].append(frame)
            }
        }
        if historyBacklog.note(pending.count) {
            BLEDiagnosticLog.shared.log("archiveBacklog kind=history rows=\(pending.count)")
        }
        let revisionCount = pendingRevisions.values.reduce(0) { $0 + $1.count }
        if revisionBacklog.note(revisionCount) {
            BLEDiagnosticLog.shared.log("archiveBacklog kind=revision rows=\(revisionCount)")
        }
        let orderedRevisionBatches = pendingRevisions
            .keys.sorted()
            .compactMap { source -> (source: String, frames: [[UInt8]])? in
                guard let frames = pendingRevisions[source], !frames.isEmpty else { return nil }
                return (source: source, frames: frames)
            }
        do {
            let opened = try open()
            flushPendingCaptureMetadata(using: opened)
            var wasDirtyOrStaleBySource: [String: Bool] = [:]
            var hadPriorV26BeforeCommit: [String: Bool] = [:]
            var hadPriorV20BeforeCommit: [String: Bool] = [:]
            for batch in orderedRevisionBatches where allowsOpticalMaintenance && batch.frames.contains(where: {
                $0.count > 1 && ($0[1] == 20 || $0[1] == 26)
            }) {
                let dirty = try opened.opticalRespiratoryBurstDirtyState(source: batch.source)
                let recipe = try opened.opticalRespiratoryBurstRecipe(source: batch.source)
                wasDirtyOrStaleBySource[batch.source] = (dirty != nil) || (recipe != HistoryDatabase.opticalRespiratoryBurstRecipe)
                hadPriorV26BeforeCommit[batch.source] = (try opened.revisionEvidenceLatest(source: batch.source, revision: 26)) != nil
                hadPriorV20BeforeCommit[batch.source] = (try opened.revisionEvidenceLatest(source: batch.source, revision: 20)) != nil
            }

            var anchored = checkpoint
            if var current = checkpoint {
                if checkpointBase == nil {
                    checkpointBase = try opened.latestSyncCheckpoint()?.checkpointSequence ?? 0
                }
                guard let base = checkpointBase, base <= UInt64(Int64.max),
                      current.checkpointSequence <= UInt64(Int64.max) - base else {
                    throw HistoryDatabase.Failure(message: "Invalid history checkpoint sequence")
                }
                current.checkpointSequence += base
                anchored = current
            }
            let progress = try opened.commitReportingProgress(
                // Pending keys are unique by unix. Sort directly into one
                // array instead of materializing and then sorting a copy.
                pending.values.sorted { $0.unix < $1.unix },
                token: token,
                checkpoint: anchored,
                revisionBatches: orderedRevisionBatches,
                burst: burst,
                stepEvidence: pendingStepEvidence
            )
            // PRAGMA data_version excludes commits on this connection.
            // Track inserts and replacements, including out-of-order replay,
            // so hydration can rebuild only the affected tail of its window.
            if let changed = progress.earliestChangedUnix {
                earliestHydrationChange = min(earliestHydrationChange ?? changed, changed)
            }
            pending.removeAll(keepingCapacity: pending.count < 8192)
            pendingStepEvidence.removeAll(keepingCapacity: pendingStepEvidence.count < 8192)
            if progress.stepEvidenceChanged { notifyDurableStepEvidence() }
            pendingRevisions.removeAll(keepingCapacity: revisionCount < 4096)
            pendingRevisionKeys.removeAll(keepingCapacity: revisionCount < 4096)
            historyBacklog.reset()
            revisionBacklog.reset()

            // Maintain derived optical respiratory bursts after durable Phase 1 commit so raw durability
            // and BLE ACK progress never stall or lose state. Identical retransmissions insert zero new
            // optical frames and skip rebuilds; out-of-order / dirty / cold batches coalesce asynchronously.
            for batch in orderedRevisionBatches {
                let insertedNewOptical = progress.insertedOpticalSources.contains(batch.source)
                let wasDirtyOrStale = wasDirtyOrStaleBySource[batch.source] ?? false

                if !insertedNewOptical {
                    if wasDirtyOrStale {
                        pendingOpticalRebuildSources.insert(batch.source)
                        scheduleCoalescedOpticalBurstRebuild()
                    }
                    continue
                }

                if wasDirtyOrStale || !allowsOpticalMaintenance {
                    streamingV26RespBySource[batch.source] = nil
                    streamingV20RespBySource[batch.source] = nil
                    pendingOpticalRebuildSources.insert(batch.source)
                    scheduleCoalescedOpticalBurstRebuild()
                    continue
                }

                var v26Decoded: [(rec: Gen5V26Record, raw: [UInt8])] = []
                var v20Decoded: [(rec: Gen5V20Record, raw: [UInt8])] = []
                for frame in batch.frames {
                    if let v26 = Gen5V26Record.decode(frame) { v26Decoded.append((v26, frame)) }
                    else if let v20 = Gen5V20Record.decode(frame) { v20Decoded.append((v20, frame)) }
                }
                guard !v26Decoded.isEmpty || !v20Decoded.isEmpty else { continue }

                v26Decoded.sort {
                    if $0.rec.header.unix != $1.rec.header.unix { return $0.rec.header.unix < $1.rec.header.unix }
                    if $0.rec.header.subsecQ15 != $1.rec.header.subsecQ15 { return $0.rec.header.subsecQ15 < $1.rec.header.subsecQ15 }
                    return $0.rec.header.recordIndex < $1.rec.header.recordIndex
                }
                v20Decoded.sort {
                    if $0.rec.header.unix != $1.rec.header.unix { return $0.rec.header.unix < $1.rec.header.unix }
                    if $0.rec.header.subsecQ15 != $1.rec.header.subsecQ15 { return $0.rec.header.subsecQ15 < $1.rec.header.subsecQ15 }
                    return $0.rec.header.recordIndex < $1.rec.header.recordIndex
                }

                let prevV26Last = streamingV26LastUnixBySource[batch.source]
                let prevV20Last = streamingV20LastUnixBySource[batch.source]
                let v26OutOfOrder = prevV26Last.flatMap { lastU in v26Decoded.first.map { $0.rec.header.unix <= lastU } } ?? false
                let v20OutOfOrder = prevV20Last.flatMap { lastU in v20Decoded.first.map { $0.rec.header.unix <= lastU } } ?? false

                // Cold post-relaunch sequential writes also coalesce through the bounded range rebuild
                // so a tail chunk seamlessly bridges across the previous session's trailing second.
                let coldBoundaryV26 = !v26Decoded.isEmpty && prevV26Last == nil
                    && (hadPriorV26BeforeCommit[batch.source] ?? false)
                    && streamingV26RespBySource[batch.source] == nil
                let coldBoundaryV20 = !v20Decoded.isEmpty && prevV20Last == nil
                    && (hadPriorV20BeforeCommit[batch.source] ?? false)
                    && streamingV20RespBySource[batch.source] == nil

                if v26OutOfOrder || v20OutOfOrder || coldBoundaryV26 || coldBoundaryV20 {
                    streamingV26RespBySource[batch.source] = nil
                    streamingV20RespBySource[batch.source] = nil
                    if let max26 = v26Decoded.last?.rec.header.unix {
                        streamingV26LastUnixBySource[batch.source] = max(prevV26Last ?? max26, max26)
                    }
                    if let max20 = v20Decoded.last?.rec.header.unix {
                        streamingV20LastUnixBySource[batch.source] = max(prevV20Last ?? max20, max20)
                    }
                    pendingOpticalRebuildSources.insert(batch.source)
                    scheduleCoalescedOpticalBurstRebuild()
                    continue
                }

                var v26State = streamingV26RespBySource[batch.source] ?? V26RespiratoryEvidence()
                var v20State = streamingV20RespBySource[batch.source] ?? V20OpticalRespiratoryEvidence()
                var newV26: [V26RespiratoryEvidence.Candidate] = []
                var newV20: [V20OpticalRespiratoryEvidence.Candidate] = []
                var lastNewV26End = v26State.acceptedBursts.last?.endUnix
                var lastNewV20End = v20State.acceptedBursts.last?.endUnix

                var idx26 = 0
                while idx26 < v26Decoded.count {
                    let unix = v26Decoded[idx26].rec.header.unix
                    let firstRaw = v26Decoded[idx26].raw
                    var conflicted = false
                    var j = idx26 + 1
                    while j < v26Decoded.count && v26Decoded[j].rec.header.unix == unix {
                        if v26Decoded[j].raw != firstRaw { conflicted = true }
                        j += 1
                    }
                    if !conflicted {
                        v26State.ingest(v26Decoded[idx26].rec)
                        if let cand = v26State.acceptedBursts.last,
                           lastNewV26End.map({ cand.endUnix > $0 }) ?? true {
                            newV26.append(cand)
                            lastNewV26End = cand.endUnix
                        }
                    }
                    idx26 = j
                }

                var idx20 = 0
                while idx20 < v20Decoded.count {
                    let unix = v20Decoded[idx20].rec.header.unix
                    let firstRaw = v20Decoded[idx20].raw
                    var conflicted = false
                    var j = idx20 + 1
                    while j < v20Decoded.count && v20Decoded[j].rec.header.unix == unix {
                        if v20Decoded[j].raw != firstRaw { conflicted = true }
                        j += 1
                    }
                    if !conflicted {
                        v20State.ingest(v20Decoded[idx20].rec)
                        if let cand = v20State.acceptedBursts.last,
                           lastNewV20End.map({ cand.endUnix > $0 }) ?? true {
                            newV20.append(cand)
                            lastNewV20End = cand.endUnix
                        }
                    }
                    idx20 = j
                }

                streamingV26RespBySource[batch.source] = v26State
                streamingV20RespBySource[batch.source] = v20State
                if let max26 = v26Decoded.last?.rec.header.unix { streamingV26LastUnixBySource[batch.source] = max26 }
                if let max20 = v20Decoded.last?.rec.header.unix { streamingV20LastUnixBySource[batch.source] = max20 }

                do {
                    _ = try opened.commitOpticalRespiratoryBursts(
                        source: batch.source,
                        v26: newV26,
                        v20: newV20,
                        clearDirtyIfCurrent: true
                    )
                    lastOpticalRebuildErrorBySource.removeValue(forKey: batch.source)
                } catch {
                    BLEDiagnosticLog.shared.log("sequential optical burst commit failed source=\(batch.source) error=\(error.localizedDescription)")
                    lastOpticalRebuildErrorBySource[batch.source] = error
                    streamingV26RespBySource[batch.source] = nil
                    streamingV20RespBySource[batch.source] = nil
                    pendingOpticalRebuildSources.insert(batch.source)
                    scheduleCoalescedOpticalBurstRebuild()
                }
            }
            return progress
        } catch {
            // Reopen after a storage failure: don't reuse a connection whose
            // rollback may itself have failed. Pending rows and source-tagged revision
            // frames survive the retry; the existing database, WAL and legacy archive stay intact.
            database = nil
            throw error
        }
    }
}

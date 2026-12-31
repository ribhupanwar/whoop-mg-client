import Foundation
import CoreFoundation

/// Opportunistic local backups: never promise precise background scheduling.
/// Existing WAL-safe snapshot and manifest are reused; storage is incremental.
actor DailyLocalBackup {
    static let shared = DailyLocalBackup()
    static let enabledKey = "strap.backup.daily.enabled"
    static let intervalKey = "strap.backup.intervalSeconds"
    static let retentionKey = "strap.backup.retentionDays"
    static let repositoryLimitKey = "strap.backup.daily.repositoryLimitGiB.v1"
    static let repositoryBudgetPauseKey = "strap.backup.daily.repositoryBudgetPause.v1"
    static let repositoryLimitChoices = [0, 1, 2, 4, 8, 16]
    static let lastSuccessKey = "strap.backup.daily.lastSuccess"
    static let lastErrorKey = "strap.backup.daily.lastError"
    static let verifiedReceiptKey = "strap.backup.daily.verifiedReceipt.v1"
    static let verificationStateKey = "strap.backup.daily.verificationState.v1"
    private static let failureRetryDelay: TimeInterval = 300
    private var running = false
    private var lastAttemptUptime: TimeInterval?

    /// A fully validated backup binds the actual inner capture time as well
    /// as the exact outer repository manifest. Neither a renamed/rewritten
    /// outer date nor the time of re-verification can make old content fresh.
    struct VerifiedSnapshot: Equatable {
        let identity: ChunkedBackupRepository.SnapshotIdentity
        let innerCreatedAt: Date

        var capturedAt: Date { min(identity.createdAt, innerCreatedAt) }
        var valid: Bool { identity.valid && innerCreatedAt.timeIntervalSince1970.isFinite }
    }

    struct VerifiedReceipt: Codable, Equatable, Sendable {
        let version: Int
        let identity: ChunkedBackupRepository.SnapshotIdentity
        let innerCreatedAt: Date
        let verifiedAt: Date

        var capturedAt: Date { min(identity.createdAt, innerCreatedAt) }
        var valid: Bool {
            version == 1 && identity.valid && innerCreatedAt.timeIntervalSince1970.isFinite
                && verifiedAt.timeIntervalSince1970.isFinite
                && identity.createdAt <= verifiedAt && innerCreatedAt <= verifiedAt
        }
    }

    enum VerificationState: String {
        case manifestMatched, noReceipt, invalidReceipt, snapshotMissing, snapshotChanged, unavailable, verificationFailed

        var explanation: String {
            switch self {
            case .manifestMatched:
                return "The previously verified snapshot manifest matched at the last check. Restore still rechecks all contents."
            case .noReceipt, .invalidReceipt:
                return "No valid automatic backup verification receipt. Existing backups may still be recoverable."
            case .snapshotMissing, .snapshotChanged:
                return "The previously verified snapshot is missing or changed. Its current availability is not confirmed."
            case .unavailable, .verificationFailed:
                return "Current backup availability could not be verified. Existing backups were retained."
            }
        }
    }

    struct ScheduleEvidence {
        let anchor: Date?
        let state: VerificationState
        var preserveOlder: Bool { state != .manifestMatched }
    }

    static func recordedReceipt(_ defaults: UserDefaults = .standard) -> VerifiedReceipt? {
        guard let bytes = defaults.data(forKey: verifiedReceiptKey), bytes.count <= 8192,
              let receipt = try? JSONDecoder().decode(VerifiedReceipt.self, from: bytes),
              receipt.valid else { return nil }
        return receipt
    }

    static func scheduleEvidence(repository: ChunkedBackupRepository, defaults: UserDefaults,
                                 now: Date) -> ScheduleEvidence {
        guard let receipt = recordedReceipt(defaults) else {
            return .init(anchor: nil, state: defaults.object(forKey: verifiedReceiptKey) == nil ? .noReceipt : .invalidReceipt)
        }
        do {
            switch try repository.identityStatus(receipt.identity) {
            case .missing: return .init(anchor: nil, state: .snapshotMissing)
            case .changed: return .init(anchor: nil, state: .snapshotChanged)
            case .matches:
                // A future clock/foreign manifest cannot defer a current backup.
                guard receipt.capturedAt <= now else { return .init(anchor: nil, state: .snapshotChanged) }
                return .init(anchor: receipt.capturedAt, state: .manifestMatched)
            }
        } catch {
            return .init(anchor: nil, state: .unavailable)
        }
    }

    /// Called only after actual staged validation plus repository read-back, or
    /// bounded recovery materialized and validated the exact same manifest.
    static func recordVerified(_ snapshot: VerifiedSnapshot,
                               defaults: UserDefaults, verifiedAt: Date = Date()) throws {
        let receipt = VerifiedReceipt(version: 1, identity: snapshot.identity,
                                      innerCreatedAt: snapshot.innerCreatedAt, verifiedAt: verifiedAt)
        guard receipt.valid else {
            throw ChunkedBackupRepository.Failure(message: "Cannot record automatic backup verification.")
        }
        let encoded = try JSONEncoder().encode(receipt)
        defaults.set(encoded, forKey: verifiedReceiptKey)
        guard recordedReceipt(defaults) == receipt else {
            throw ChunkedBackupRepository.Failure(message: "Cannot record automatic backup verification.")
        }
        // Legacy date remains a display aid, never schedule authority.
        defaults.set(receipt.capturedAt, forKey: lastSuccessKey)
        defaults.set(VerificationState.manifestMatched.rawValue, forKey: verificationStateKey)
    }

    static func interval(_ defaults: UserDefaults = .standard) -> TimeInterval? {
        let seconds = defaults.object(forKey: intervalKey) as? Int ?? 86_400
        guard [0, 3_600, 21_600, 43_200, 86_400, 604_800].contains(seconds) else { return 86_400 }
        return seconds == 0 ? nil : TimeInterval(seconds)
    }

    /// Missing/default preference preserves existing behavior. A malformed
    /// explicit value must not silently turn a selected limit into unlimited.
    static func repositoryLimitBytes(_ defaults: UserDefaults = .standard) throws -> Int64? {
        guard let value = defaults.object(forKey: repositoryLimitKey) else { return nil }
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let gib = Int(exactly: number.doubleValue),
              Self.repositoryLimitChoices.contains(gib) else {
            throw ChunkedBackupRepository.StorageBudgetFailure.unavailable
        }
        return gib == 0 ? nil : Int64(gib) * 1_073_741_824
    }

    static func retentionDays(_ defaults: UserDefaults = .standard) -> Int? {
        let days = defaults.object(forKey: retentionKey) as? Int ?? 30
        return days == 0 ? nil : ([7, 30].contains(days) ? days : 30)
    }

    static func canAttemptAfterFailure(lastUptime: TimeInterval?, nowUptime: TimeInterval) -> Bool {
        guard let lastUptime else { return true }
        return nowUptime - lastUptime >= failureRetryDelay
    }

    static func isDue(now: Date, lastSuccess: Date?, interval: TimeInterval?) -> Bool {
        guard let interval else { return false }
        guard let lastSuccess else { return true }
        return now.timeIntervalSince(lastSuccess) >= interval
    }

    /// Checks exact receipt identity before opening preferences or preparing
    /// a new snapshot. All work runs on the existing utility actor caller,
    /// not the main-thread status presentation.
    @discardableResult
    func runIfDueDeferred(now: Date = Date(), defaults: UserDefaults = .standard,
                          supportDirectory: URL? = nil, documentsDirectory: URL? = nil) -> Bool {
        // Explicit directories also let native tests exercise the real actor
        // and writer without using the installed app's private archive.
        runIfDue(preferenceSource: { .defaults(defaults) }, now: now, defaults: defaults,
                 supportDirectory: supportDirectory, documentsDirectory: documentsDirectory)
    }

    func runIfDue(preferences: [String: Any], now: Date = Date()) {
        _ = runIfDue(preferenceSource: { .dictionary(preferences) }, now: now, defaults: .standard,
                     supportDirectory: nil, documentsDirectory: nil)
    }

    struct RecoveryResult {
        let verified: VerifiedSnapshot?
        let hadReadIssue: Bool
    }

    /// At most five candidate metadata reads and ONE recent unknown full
    /// reconstruction. Never adopt old/stale dates or repeat a huge scan on
    /// every foreground. A failed/unknown candidate is preserved.
    static func recoverRecentSnapshot(repository: ChunkedBackupRepository, directory: URL,
                                      now: Date, cadence: TimeInterval,
                                      cancelled: @escaping () -> Bool = { Task<Never, Never>.isCancelled }) -> RecoveryResult {
        guard !cancelled() else { return .init(verified: nil, hadReadIssue: true) }
        let candidates: [URL]
        do { candidates = try repository.scheduleCandidatesNewestFirst() }
        catch { return .init(verified: nil, hadReadIssue: true) }
        var hadIssue = false
        for url in candidates.prefix(5) {
            guard !cancelled() else { return .init(verified: nil, hadReadIssue: true) }
            let identity: ChunkedBackupRepository.SnapshotIdentity
            do { identity = try repository.scheduleIdentity(url.deletingPathExtension().lastPathComponent) }
            catch { hadIssue = true; continue }
            guard identity.createdAt <= now,
                  !isDue(now: now, lastSuccess: identity.createdAt, interval: cadence) else { continue }
            let temporary = directory.appendingPathComponent(".pending-verify-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            do {
                try repository.materialize(identity.id, to: temporary, cancelled: cancelled)
                guard !cancelled() else { throw CancellationError() }
                let manifest = try StrapBackup.validate(temporary).manifest
                let inner = manifest.createdAt
                let verified = VerifiedSnapshot(identity: identity, innerCreatedAt: inner)
                // The outer date was merely an inexpensive candidate filter.
                // An old or future inner capture never mints a fresh receipt.
                guard verified.valid, inner <= now,
                      !isDue(now: now, lastSuccess: verified.capturedAt, interval: cadence) else {
                    return .init(verified: nil, hadReadIssue: true)
                }
                // A checksum-valid historical archive can faithfully contain
                // a damaged SQLite page. Only this bounded unknown-receipt
                // materialization needs a structural check; new creation is
                // already checked and a current receipt is a past observation.
                if manifest.files.contains(where: { $0.path == "history.sqlite" }) {
                    try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(
                        temporary.appendingPathComponent("history.sqlite"), shouldCancel: cancelled)
                } else if manifest.database != nil {
                    // Preserve genuine legacy plist-only backups, not a
                    // contradictory database summary with no copied database.
                    throw BackupSQLiteIntegrity.Failure.unverifiable
                }
                guard !cancelled() else { throw CancellationError() }
                guard try repository.identityStatus(identity) == .matches else {
                    throw ChunkedBackupRepository.Failure(message: "Automatic backup changed during verification.")
                }
                guard !cancelled() else { throw CancellationError() }
                return .init(verified: verified, hadReadIssue: hadIssue)
            } catch {
                // One bounded full attempt. A corrupt latest snapshot must not
                // remove an older known-good backup or cause endless scans.
                return .init(verified: nil, hadReadIssue: true)
            }
        }
        return .init(verified: nil, hadReadIssue: hadIssue)
    }

    @discardableResult
    private func runIfDue(preferenceSource: () throws -> PersistenceDiagnostics.PreferenceSource,
                          now: Date, defaults: UserDefaults, supportDirectory: URL?, documentsDirectory: URL?) -> Bool {
        guard !running, defaults.bool(forKey: Self.enabledKey),
              let cadence = Self.interval(defaults) else { return false }
        running = true
        defer { running = false }
        let fm = FileManager.default
        guard let support = supportDirectory ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let documents = documentsDirectory ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        let directory = support.appendingPathComponent("daily-backups", isDirectory: true)
        let repository = Self.repository(in: directory)
        do {
            // Never fall back to plaintext when encryption's key is unavailable.
            if BackupEncryptionManager(store: StrapBackup.defaultKeyStore).isEnabled(repositoryRoot: repository.root),
               repository.keys == nil {
                defaults.set(VerificationState.unavailable.rawValue, forKey: Self.verificationStateKey)
                defaults.set(BackupKeyRequired().localizedDescription, forKey: Self.lastErrorKey)
                return false
            }
            let evidence = Self.scheduleEvidence(repository: repository, defaults: defaults, now: now)
            defaults.set(evidence.state.rawValue, forKey: Self.verificationStateKey)
            guard Self.isDue(now: now, lastSuccess: evidence.anchor, interval: cadence) else { return false }
            let uptime = ProcessInfo.processInfo.systemUptime
            guard Self.canAttemptAfterFailure(lastUptime: lastAttemptUptime, nowUptime: uptime) else { return false }
            lastAttemptUptime = uptime
            let repositoryLimit = try Self.repositoryLimitBytes(defaults)
            let budgetStillSelected = {
                do { return try Self.repositoryLimitBytes(defaults) == repositoryLimit }
                catch { return false }
            }
            defaults.removeObject(forKey: Self.repositoryBudgetPauseKey)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            // The opted-in cap never removes old interrupted artifacts or
            // prunes existing backups to make room.
            if repositoryLimit == nil, budgetStillSelected() { Self.removeInterruptedStaging(in: directory) }
            // If a previous commit reached manifest publication but not its
            // receipt, prove an actually recent saved snapshot before skipping.
            let recovered = Self.recoverRecentSnapshot(repository: repository, directory: directory,
                                                        now: now, cadence: cadence)
            // A cancelled recovery is not a reason to record success or
            // proceed to a fresh expensive backup in the cancelled task.
            guard !Task<Never, Never>.isCancelled else { return false }
            if let verified = recovered.verified {
                try Self.recordVerified(verified, defaults: defaults)
                lastAttemptUptime = nil
                if !recovered.hadReadIssue { defaults.removeObject(forKey: Self.lastErrorKey) }
                return true
            }
            guard budgetStillSelected() else { throw ChunkedBackupRepository.StorageBudgetFailure.selectionChanged }
            // A previously published generation may need only its verified
            // receipt, even at/over the cap. Apply the headroom gate to NEW
            // generation creation, after bounded read-only adoption above.
            if let repositoryLimit {
                _ = try repository.requireStorageHeadroom(limit: repositoryLimit,
                    cancelled: { Task<Never, Never>.isCancelled })
            }
            let preserveOlder = repositoryLimit != nil || evidence.preserveOlder || recovered.hadReadIssue
            let archives = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])
                .filter { $0.pathExtension.lowercased() == "zip" && $0.lastPathComponent.hasPrefix("STRAP-backup-") }
            try Self.requireStagingSpace(support: support, documents: documents)
            let staging = directory.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            var verified: VerifiedSnapshot?
            _ = try PersistenceDiagnostics.write(
                support: support, documents: documents, preferenceSource: preferenceSource,
                destinationDirectory: staging, fullBackup: true, defaults: defaults,
                packager: { folder, manifest in
                    guard budgetStillSelected() else { throw ChunkedBackupRepository.StorageBudgetFailure.selectionChanged }
                    let snapshot = try Self.publishVerifiedSnapshot(folder: folder, manifest: manifest,
                        repository: repository, now: now, storageLimitBytes: repositoryLimit,
                        budgetStillSelected: budgetStillSelected)
                    verified = snapshot
                    return repository.root.appendingPathComponent("snapshots/" + snapshot.identity.id + ".json")
                })
            guard let verified, try repository.identityStatus(verified.identity) == .matches else {
                throw ChunkedBackupRepository.Failure(message: "Missing automatic backup verification receipt.")
            }
            try Self.recordVerified(verified, defaults: defaults)
            let identity = verified.identity
            // Only failed attempts are throttled; deletion of a successfully
            // verified recent snapshot immediately reopens ordinary eligibility.
            lastAttemptUptime = nil

            // Never prune on evidence uncertainty, even after creating a new
            // good snapshot. Also ensure the exact verified ID is the newest
            // before using the existing newest-preserving retention policy.
            var retentionError: Error?
            if !preserveOlder,
               repository.manifestFilesNewestFirst().first?.deletingPathExtension().lastPathComponent == identity.id,
               budgetStillSelected() {
                // A cap selected while an uncapped generation was already
                // being committed forbids starting its old retention pass.
                // Malformed/new settings conservatively preserve old copies.
                if let days = Self.retentionDays(defaults) {
                    let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
                    do {
                        if budgetStillSelected() { try repository.prune(olderThan: cutoff) }
                        for old in archives {
                            guard budgetStillSelected() else { break }
                            let created = (try? old.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
                            if created < cutoff, budgetStillSelected() { try? fm.removeItem(at: old) }
                        }
                    } catch { retentionError = error }
                } else {
                    if budgetStillSelected() {
                        do { try repository.cleanup() } catch { retentionError = error }
                    }
                }
            }
            if let retentionError {
                defaults.set(retentionError.localizedDescription, forKey: Self.lastErrorKey)
            } else { defaults.removeObject(forKey: Self.lastErrorKey) }
            return true
        } catch is CancellationError {
            return false
        } catch let error as ChunkedBackupRepository.StorageBudgetFailure {
            defaults.set(error.localizedDescription, forKey: Self.repositoryBudgetPauseKey)
            // This is scheduling admission, not lost or newly verified data.
            // Keep the last actual receipt and initial availability evidence.
            return true
        } catch {
            defaults.set(VerificationState.verificationFailed.rawValue, forKey: Self.verificationStateKey)
            defaults.set(error.localizedDescription, forKey: Self.lastErrorKey)
            return true
        }
    }

    /// Phase B1 private source-copy lease only. Actual production export/UI
    /// callers are deliberately absent. The exact recorded receipt and existing
    /// key are required; the synchronous non-escaping consumer executes while
    /// this actor and the repository's read lease remain owned.
    func withRecordedPriorFullCopy<Value: Sendable>(expectedReceipt: VerifiedReceipt,
        confirmedPrivateDatedInspection: Bool,supportDirectory: URL? = nil,
        isolatedDefaultsSuite: String? = nil,keyStore: BackupKeyStoring = StrapBackup.defaultKeyStore,
        cancellation: ChunkedBackupRepository.ReceiptProofCancellation,
        progress: Progress? = nil,
        consume: @Sendable (ChunkedBackupRepository.DatedReceiptCopyLease) throws -> Value)
        throws -> Value {
        guard confirmedPrivateDatedInspection,!running,
              let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              Self.recordedReceipt(defaults)==expectedReceipt,
              let support=supportDirectory ?? FileManager.default.urls(
                for:.applicationSupportDirectory,in:.userDomainMask).first
        else {throw ChunkedBackupRepository.DatedCopyFailure.invalidContext}
        if cancellation.isCancelled {throw CancellationError()}
        if progress?.isCancelled==true {cancellation.cancel();throw CancellationError()}
        let repository=try Self.priorEvidenceRepository(support:support,receipt:expectedReceipt,keyStore:keyStore)
        let value=try repository.withDatedReceiptCopy(expectedReceipt,support:support,
            cancellation:cancellation,progress:progress,currentReceipt:{Self.recordedReceipt(defaults)},consume:consume)
        // Repository completed its terminal no-callback receipt/file/cleanup
        // proof. Never invoke an overridable Progress getter after it.
        if cancellation.isCancelled {throw CancellationError()}
        guard Self.recordedReceipt(defaults)==expectedReceipt else {
            throw ChunkedBackupRepository.DatedCopyFailure.invalidContext
        }
        // A detached result of the now-closed inspection, never a backup,
        // restore, ownership/checkpoint mutation or new verification receipt.
        return value
    }

    /// Disconnected dated-only local archive backend. Consent describes an
    /// older plaintext package, not a fresh backup or restore. The actor
    /// retains the exact recorded old receipt/key and has no active caller.
    func prepareRecordedPriorDatedArchive(expectedReceipt:VerifiedReceipt,
        confirmedOlderPlaintextExport:Bool,supportDirectory:URL?=nil,
        isolatedDefaultsSuite:String?=nil,keyStore:BackupKeyStoring=StrapBackup.defaultKeyStore,
        cancellation:ChunkedBackupRepository.ReceiptProofCancellation,progress:Progress?=nil)
        throws->ChunkedBackupRepository.PreparedDatedArchive {
        guard confirmedOlderPlaintextExport,!running,
              let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              Self.recordedReceipt(defaults)==expectedReceipt,
              let support=supportDirectory ?? FileManager.default.urls(
                for:.applicationSupportDirectory,in:.userDomainMask).first
        else {throw ChunkedBackupRepository.DatedCopyFailure.invalidContext}
        if cancellation.isCancelled {throw CancellationError()}
        if progress?.isCancelled==true {cancellation.cancel();throw CancellationError()}
        guard DatedArchiveHandoff.pendingStatus(support:support,defaults:defaults) == .none
        else {throw DatedArchiveHandoff.Failure.held}
        let repository=try Self.priorEvidenceRepository(support:support,receipt:expectedReceipt,keyStore:keyStore)
        let result=try repository.prepareDatedPriorArchive(expectedReceipt,support:support,cancellation:cancellation,
            progress:progress,currentReceipt:{Self.recordedReceipt(defaults)})
        // Terminal actual actor receipt/token only; never query overridable
        // Progress after the protected local archive's final FD proof.
        if cancellation.isCancelled {throw CancellationError()}
        guard Self.recordedReceipt(defaults)==expectedReceipt,
              result.pendingReceipt.origin.sourceReceipt==expectedReceipt
        else {throw ChunkedBackupRepository.DatedCopyFailure.invalidContext}
        // Confirm the actual original published identity still qualifies
        // after the creator scope closes, before persisting any durable
        // expected identity. This is read-only, never adoption by path.
        let local=try DatedArchiveHandoff.reverify(support:support,expected:result.pendingReceipt,token:cancellation)
        if cancellation.isCancelled {throw CancellationError()}
        guard local==result.archiveURL,Self.recordedReceipt(defaults)==expectedReceipt
        else {throw DatedArchiveHandoff.Failure.changed}
        // Separate private *dated artifact identity* only. If interrupted
        // before persistence, unknown pending remains held. This does not
        // change the automatic receipt, verification date or restore state.
        try DatedArchiveHandoff.record(result.pendingReceipt,defaults:defaults)
        if cancellation.isCancelled {throw CancellationError()}
        return result
    }

    /// User specifically selected this already-prepared older artifact and
    /// confirmed unencrypted Files copy. Reverify exact saved identity on
    /// actual held descriptors. The automatic receipt may have advanced:
    /// the saved local dated artifact never gains later/current coverage.
    func prepareDatedFilesHandoff(expectedOperationID:UUID,confirmedOlderPlaintextExport:Bool,
        supportDirectory:URL?=nil,isolatedDefaultsSuite:String?=nil,
        cancellation:ChunkedBackupRepository.ReceiptProofCancellation)
        throws->DatedArchiveHandoff.FilesRequest {
        guard confirmedOlderPlaintextExport,!running,
              let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              let receipt=DatedArchiveHandoff.recorded(defaults),receipt.operationID==expectedOperationID,
              let support=supportDirectory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
        else {throw DatedArchiveHandoff.Failure.held}
        let archive=try DatedArchiveHandoff.reverify(support:support,expected:receipt,token:cancellation)
        if cancellation.isCancelled {throw CancellationError()}
        guard DatedArchiveHandoff.recorded(defaults)==receipt else {throw DatedArchiveHandoff.Failure.changed}
        let transport=ExternalBackupTransport.Request(id:UUID(),localZIP:archive,archive:receipt.identity,
            snapshotCreatedAt:receipt.date)
        return .init(transport:transport,artifact:receipt)
    }

    /// Local source recheck after the system picker only. A callback is
    /// not destination verification or cloud upload, and does not update
    /// either automatic or legacy Files handoff receipts. No cleanup.
    func finishDatedFilesHandoff(_ request:DatedArchiveHandoff.FilesRequest,outcome:ExternalBackupTransport.Outcome,
        supportDirectory:URL?=nil,isolatedDefaultsSuite:String?=nil,
        cancellation:ChunkedBackupRepository.ReceiptProofCancellation)throws->Bool {
        guard outcome == .handedOff else {return false}
        guard !running,let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              let receipt=DatedArchiveHandoff.recorded(defaults),receipt==request.artifact,
              request.transport.archive==receipt.identity,request.transport.snapshotCreatedAt==receipt.date,
              let support=supportDirectory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
        else {throw DatedArchiveHandoff.Failure.changed}
        let archive=try DatedArchiveHandoff.reverify(support:support,expected:receipt,token:cancellation)
        if cancellation.isCancelled {throw CancellationError()}
        guard archive==request.transport.localZIP,DatedArchiveHandoff.recorded(defaults)==receipt
        else {throw DatedArchiveHandoff.Failure.changed}
        return true
    }

    #if os(iOS)
    /// Bind the exact recorded local dated artifact before a user selection.
    /// This is not a new backup or verification receipt. There is no saved
    /// external URL or bookmark; the request exists only for this picker.
    func prepareDatedReadback(expectedOperationID:UUID,confirmedReadOnlySelection:Bool,
        supportDirectory:URL?=nil,isolatedDefaultsSuite:String?=nil,
        cancellation:ChunkedBackupRepository.ReceiptProofCancellation)throws->DatedExternalReadback.Request {
        guard confirmedReadOnlySelection,!running,
              let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              let receipt=DatedArchiveHandoff.recorded(defaults),receipt.operationID==expectedOperationID,
              let support=supportDirectory ?? FileManager.default.urls(
                for:.applicationSupportDirectory,in:.userDomainMask).first,
              DatedArchiveHandoff.pendingStatus(support:support,defaults:defaults)
                == .recorded(operationID:receipt.operationID,date:receipt.date,bytes:receipt.archive.bytes)
        else {throw DatedExternalReadback.Failure.staleArtifact}
        if cancellation.isCancelled {throw CancellationError()}
        return .init(id:UUID(),artifact:receipt)
    }

    /// After an explicit open-in-place Files selection, reverify the exact
    /// old local artifact before and after an independent bounded read of
    /// the selected ZIP. Only the observed matching bytes/time are returned.
    /// No restore, file mutation, external receipt, or new automatic freshness.
    func verifyDatedSelectedCopy(_ request:DatedExternalReadback.Request,selected:URL,
        supportDirectory:URL?=nil,isolatedDefaultsSuite:String?=nil,
        cancellation:ChunkedBackupRepository.ReceiptProofCancellation)throws->DatedExternalReadback.Observation {
        guard !running,let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              request.artifact.valid,DatedArchiveHandoff.recorded(defaults)==request.artifact,
              let support=supportDirectory ?? FileManager.default.urls(
                for:.applicationSupportDirectory,in:.userDomainMask).first
        else {throw DatedExternalReadback.Failure.staleArtifact}
        if cancellation.isCancelled {throw CancellationError()}
        let original:URL
        do {original=try DatedArchiveHandoff.reverify(support:support,expected:request.artifact,token:cancellation)}
        catch is CancellationError {throw CancellationError()}
        catch {throw DatedExternalReadback.Failure.staleArtifact}
        guard DatedArchiveHandoff.recorded(defaults)==request.artifact else {throw DatedExternalReadback.Failure.staleArtifact}
        let matchedAt=try DatedExternalReadback.readSelected(selected,expected:request,token:cancellation)
        // Scope/coordination and the external reader have already closed.
        // Later receipt/identity mismatch cannot create an observation.
        if cancellation.isCancelled {throw CancellationError()}
        guard DatedArchiveHandoff.recorded(defaults)==request.artifact else {throw DatedExternalReadback.Failure.staleArtifact}
        do {
            guard try DatedArchiveHandoff.reverify(support:support,expected:request.artifact,token:cancellation)==original
            else {throw DatedExternalReadback.Failure.staleArtifact}
        } catch is CancellationError {throw CancellationError()}
        catch {throw DatedExternalReadback.Failure.staleArtifact}
        if cancellation.isCancelled {throw CancellationError()}
        guard DatedArchiveHandoff.recorded(defaults)==request.artifact else {throw DatedExternalReadback.Failure.staleArtifact}
        return .init(request:request,matchedAt:matchedAt)
    }
    #endif

    /// Explicit local-only prior recovery evidence API.
    /// The existing last verified receipt, not a selected filename/date or
    /// newly minted receipt, binds this inspection. No scheduling/retention
    /// state, current data, preferences or backup files are changed.
    func inspectRecordedPriorCaptureEvidence(filename: String,
        expectedReceipt: VerifiedReceipt? = nil,
        supportDirectory: URL? = nil, defaults: UserDefaults = .standard,
        keyStore: BackupKeyStoring = StrapBackup.defaultKeyStore,
        cancellation: ChunkedBackupRepository.ReceiptProofCancellation? = nil,
        includeRedactedStage: Bool = false)
        throws -> ChunkedBackupRepository.PriorCaptureEvidence {
        if cancellation?.isCancelled == true { throw CancellationError() }
        guard !running else {
            throw ChunkedBackupRepository.priorEvidenceFailure(.repositoryUnavailable,includeRedactedStage:includeRedactedStage)
        }
        guard let receipt=Self.recordedReceipt(defaults),
              expectedReceipt == nil || expectedReceipt == receipt,
              let support=supportDirectory ?? FileManager.default.urls(
                  for:.applicationSupportDirectory,in:.userDomainMask).first
        else { throw ChunkedBackupRepository.priorEvidenceFailure(.receiptOrContext,includeRedactedStage:includeRedactedStage) }
        let repository: ChunkedBackupRepository
        do { repository=try Self.priorEvidenceRepository(support:support,receipt:receipt,keyStore:keyStore) }
        catch {
            if includeRedactedStage { throw ChunkedBackupRepository.PriorEvidenceDiagnostic(stage:.keyOrEnvelope) }
            throw error
        }
        // Existing private support parent, no dedicated persistent scratch
        // directory creation and no reuse of unknown interrupted artifacts.
        let target=support.appendingPathComponent(".backup-recovery-evidence-"+UUID().uuidString,isDirectory:true)
        let result=try repository.inspectPriorCaptureEvidence(receipt,
            captureName:filename,scratchDestination:target,cancellation:cancellation,
            includeRedactedStage:includeRedactedStage)
        if cancellation?.isCancelled == true { throw CancellationError() }
        guard Self.recordedReceipt(defaults)==receipt else {
            throw ChunkedBackupRepository.priorEvidenceFailure(.priorRecheck,includeRedactedStage:includeRedactedStage)
        }
        return result
    }

    private static func recoveryPreviewDefaults(_ isolatedDefaultsSuite: String?) -> UserDefaults? {
        if let isolatedDefaultsSuite { return UserDefaults(suiteName:isolatedDefaultsSuite) }
        return .standard
    }
    static func recordedRecoveryPreviewReceipt(isolatedDefaultsSuite: String?) -> VerifiedReceipt? {
        guard let defaults=recoveryPreviewDefaults(isolatedDefaultsSuite) else { return nil }
        return recordedReceipt(defaults)
    }
    // Use the value-only suite selector across actor boundaries; never carry
    // a mutable UserDefaults object across an async lease or actor hop.
    func inspectRecordedPriorCaptureForRecoveryPreview(filename:String,expectedReceipt:VerifiedReceipt,
        supportDirectory:URL?,isolatedDefaultsSuite:String?,
        cancellation:ChunkedBackupRepository.ReceiptProofCancellation,
        includeRedactedStage:Bool=false) throws -> ChunkedBackupRepository.PriorCaptureEvidence {
        guard let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite) else {
            throw ChunkedBackupRepository.priorEvidenceFailure(.receiptOrContext,includeRedactedStage:includeRedactedStage)
        }
        return try inspectRecordedPriorCaptureEvidence(filename:filename,expectedReceipt:expectedReceipt,
            supportDirectory:supportDirectory,defaults:defaults,cancellation:cancellation,
            includeRedactedStage:includeRedactedStage)
    }

    /// Exact receipt and manifest re-observation after a separately scoped
    /// current-file read. No new key, backup, restore, or freshness receipt.
    func requireRecordedPriorEvidenceManifest(_ receipt: VerifiedReceipt,
        supportDirectory: URL? = nil, isolatedDefaultsSuite: String? = nil,
        keyStore: BackupKeyStoring = StrapBackup.defaultKeyStore,
        cancellation: ChunkedBackupRepository.ReceiptProofCancellation) throws {
        if cancellation.isCancelled { throw CancellationError() }
        guard let defaults=Self.recoveryPreviewDefaults(isolatedDefaultsSuite),
              !running, Self.recordedReceipt(defaults)==receipt,
              let support=supportDirectory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
        else { throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable }
        let repository=try Self.priorEvidenceRepository(support:support,receipt:receipt,keyStore:keyStore)
        try repository.requirePriorEvidenceManifest(receipt,cancellation:cancellation)
        if cancellation.isCancelled { throw CancellationError() }
        guard Self.recordedReceipt(defaults)==receipt else { throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable }
    }
    private static func priorEvidenceRepository(support:URL,receipt:VerifiedReceipt,keyStore:BackupKeyStoring)
        throws -> ChunkedBackupRepository {
        let directory=support.appendingPathComponent("daily-backups",isDirectory:true)
        var repository=ChunkedBackupRepository(root:directory.appendingPathComponent("repository",isDirectory:true))
        let manager=BackupEncryptionManager(store:keyStore)
        let envelope=BackupEncryptionManager.envelopeURL(repository.root)
        // Bounded private key-envelope read for existing local credentials
        // only; never create, recover, save or replace repository keys.
        let envelopeExists: Bool
        do {
            let attributes=try FileManager.default.attributesOfItem(atPath:envelope.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes=attributes[.size] as? NSNumber,
                  bytes.int64Value>0,bytes.int64Value<=16*1024 else {
                throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
            }
            envelopeExists = true
        } catch let e as NSError where e.domain==NSCocoaErrorDomain &&
            (e.code==NSFileNoSuchFileError || e.code==NSFileReadNoSuchFileError) {
            envelopeExists = false
        } catch {
            throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
        }
        if envelopeExists {
            do {
                guard let keys=try manager.keys(repositoryRoot:repository.root) else {
                    throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
                }
                repository.keys=keys
            } catch { throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable }
        } else if receipt.identity.version != 1 {
            throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
        }
        return repository
    }

    /// Attaches the repository key when encryption is enabled and the Keychain
    /// (or a just-supplied recovery key) provides it.
    static func repository(in directory: URL, keyStore: BackupKeyStoring = StrapBackup.defaultKeyStore) -> ChunkedBackupRepository {
        var repository = ChunkedBackupRepository(root: directory.appendingPathComponent("repository", isDirectory: true))
        repository.keys = try? BackupEncryptionManager(store: keyStore).keys(repositoryRoot: repository.root)
        return repository
    }

    /// Removes `.pending-*` staging trees left by a backup that was interrupted.
    /// Runs only while no backup is active in this process.
    static func removeInterruptedStaging(in directory: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(".pending-") {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    struct StagingEstimate {
        let databaseBytes: UInt64?
        let captureBytes: UInt64?

        var knownFloor: UInt64? {
            guard let databaseBytes else { return nil }
            let (floor, overflow) = databaseBytes.addingReportingOverflow(UInt64(ChunkedBackupRepository.defaultReserveBytes))
            return overflow ? nil : floor
        }
    }

    /// Estimate logical capture bytes with a streaming, checked inventory, not
    /// a raw-row scan or an array of the whole directory. File copies may clone
    /// or deduplicate on APFS; logical auxiliary sizes are advisory, not a
    /// guaranteed physical allocation floor.
    static func stagingEstimate(support: URL, documents: URL) -> StagingEstimate {
        let fm = FileManager.default
        let database = PersistenceDiagnostics.estimatedSQLiteSnapshotBytes(
            support.appendingPathComponent("strap-history-v18.sqlite"))
        var captures: UInt64 = 0
        var complete = true
        let roots = [(documents.appendingPathComponent("captures"), true),
                     (support.appendingPathComponent("sleep-recovery"), false)]
        for (folder, captureOnly) in roots {
            do {
                let attributes = try fm.attributesOfItem(atPath: folder.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                    complete = false; continue
                }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                continue
            } catch { complete = false; continue }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let entries = fm.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                errorHandler: { _, _ in complete = false; return false }) else { complete = false; continue }
            for case let url as URL in entries {
                do {
                    let values = try url.resourceValues(forKeys: keys)
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                    if captureOnly && !["bin", "json", "raw", "jsonl", CaptureRecord.fileExtension].contains(url.pathExtension.lowercased()) {
                        continue
                    }
                    guard let size = values.fileSize, let bytes = UInt64(exactly: size) else { complete = false; continue }
                    let (next, overflow) = captures.addingReportingOverflow(bytes)
                    guard !overflow else { complete = false; break }
                    captures = next
                } catch { complete = false }
            }
        }
        return .init(databaseBytes: database, captureBytes: complete ? captures : nil)
    }

    @discardableResult
    static func requireStagingSpace(support: URL, documents: URL,
                                    availableBytes: (URL) -> Int64? = ChunkedBackupRepository.freeBytes) throws -> StagingEstimate {
        let estimate = stagingEstimate(support: support, documents: documents)
        // Committed SQLite page growth is included without counting obsolete
        // WAL frames twice. Unknown capacity is not a preflight denial; actual
        // snapshot writes and repository budget guards still fail closed.
        if let floor = estimate.knownFloor, let free = availableBytes(support).flatMap({ UInt64(exactly: $0) }), free < floor {
            let more = String(format: "%.2f", Double(floor - free) / Double(1024 * 1024 * 1024))
            throw ChunkedBackupRepository.Failure(message: "Free at least about " + more
                + " GiB more for the committed SQLite snapshot and reserve; other files may require more. Existing backups are unchanged.")
        }
        return estimate
    }

    /// Publishes exactly the files the staged manifest validates. Unexpected
    /// files, including transaction sidecars, are never removed to make an
    /// invalid staging tree appear complete.
    static func publishSnapshot(folder: URL, manifest: PersistenceDiagnostics.Manifest,
                                repository: ChunkedBackupRepository, now: Date) throws -> URL {
        let verified = try publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repository, now: now)
        return repository.root.appendingPathComponent("snapshots/" + verified.identity.id + ".json")
    }

    static func publishVerifiedSnapshot(folder: URL, manifest: PersistenceDiagnostics.Manifest,
                                        repository: ChunkedBackupRepository, now: Date,
                                        storageLimitBytes: Int64? = nil,
                                        budgetStillSelected: () -> Bool = { true }) throws -> VerifiedSnapshot {
        let manifestURL = folder.appendingPathComponent("manifest.json")
        let manifestRecord = try PersistenceDiagnostics.fileRecord(manifestURL, relativePath: "manifest.json")
        let validated = try StrapBackup.validate(folder).manifest
        let afterValidation = try PersistenceDiagnostics.fileRecord(manifestURL, relativePath: "manifest.json")
        guard afterValidation.bytes == manifestRecord.bytes, afterValidation.sha256 == manifestRecord.sha256,
              manifest.formatVersion == validated.formatVersion, manifest.purpose == validated.purpose,
              manifest.files.count == validated.files.count,
              zip(manifest.files, validated.files).allSatisfy({
                  $0.0.path == $0.1.path && $0.0.bytes == $0.1.bytes && $0.0.sha256 == $0.1.sha256
              }) else {
            throw ChunkedBackupRepository.Failure(message: "Automatic backup manifest changed during validation.")
        }
        // The validated on-disk manifest is authoritative, not an unchecked
        // caller value. Bind its exact bytes into the repository commit.
        let listed = validated.files.filter { !$0.path.hasPrefix("source-inventory/") }
        let files = listed.map { ChunkedBackupRepository.SourceFile(path: $0.path, expectedSHA256: $0.sha256) }
            + [ChunkedBackupRepository.SourceFile(path: "manifest.json", expectedSHA256: manifestRecord.sha256)]
        let id: String
        if let storageLimitBytes {
            id = try repository.commitCapped(folder: folder, files: files, now: now,
                storageLimitBytes: storageLimitBytes, cancelled: { Task<Never, Never>.isCancelled },
                budgetStillSelected: budgetStillSelected).snapshot.id
        } else {
            id = try repository.commit(folder: folder, files: files, now: now).snapshot.id
        }
        // If read-back fails, retain the unknown newly published manifest and
        // all older backups; it is not a success receipt and may be recoverable.
        let identity = try repository.verifyAndIdentify(id)
        let verified = VerifiedSnapshot(identity: identity, innerCreatedAt: validated.createdAt)
        guard verified.valid else {
            throw ChunkedBackupRepository.Failure(message: "Automatic backup capture time was not verified.")
        }
        return verified
    }

}

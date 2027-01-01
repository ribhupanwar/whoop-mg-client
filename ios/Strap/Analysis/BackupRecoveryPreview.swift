import Foundation

/// A deliberately narrow, read-only check of ONE supported older capture.
/// A match describes observations made in this call, not a reusable repair
/// authorization or a valid current backup. Nothing identifying leaves it.
enum BackupRecoveryPreview: Equatable, Sendable {
    case candidate, noCandidate, noPriorReceipt, priorUnavailable, insufficientSpace
    case currentUnavailable, evidenceMismatch, cancelled, alreadyChecking

    var message: String {
        let unchanged = " Original data and backups are unchanged. This is not a verified backup."
        switch self {
        case .candidate:
            return "Matching prior ownership and byte evidence was found for one capture. A repair would still require fresh verification." + unchanged
        case .noCandidate:
            return "No supported incomplete-prefix candidate was found. Other backup verification blockers were not checked." + unchanged
        case .noPriorReceipt:
            return "There is no valid recorded prior automatic backup receipt for this check." + unchanged
        case .priorUnavailable:
            return "The selected prior backup evidence is unavailable, incomplete, or changed." + unchanged
        case .insufficientSpace:
            return "Not enough free storage to safely inspect the prior history database." + unchanged
        case .currentUnavailable:
            return "Current capture evidence is busy, unavailable, incomplete, or changed. Let sync finish before checking again." + unchanged
        case .evidenceMismatch:
            return "The current capture does not match the required prior ownership or byte evidence." + unchanged
        case .cancelled:
            return "Recovery evidence check cancelled." + unchanged
        case .alreadyChecking:
            return "A recovery evidence check is already running."
        }
    }
    /// A diagnostic stage is additional presentation only. The underlying
    /// preview outcome and all admission rules remain unchanged.
    struct Report: Equatable, Sendable {
        let outcome: BackupRecoveryPreview
        let priorStage: ChunkedBackupRepository.PriorEvidenceStage?

        init(_ outcome: BackupRecoveryPreview, priorStage: ChunkedBackupRepository.PriorEvidenceStage? = nil) {
            self.outcome = outcome
            self.priorStage = outcome == .priorUnavailable ? (priorStage ?? .unspecified) : nil
        }

        var message: String {
            guard let priorStage else { return outcome.message }
            return outcome.message + "\nCheck stopped at: " + priorStage.explanation
        }
    }

    private enum Hold: Error { case mismatch, priorChanged }
    private final class Admission: @unchecked Sendable {
        private let lock=NSLock()
        private var active=false
        func enter()->Bool { lock.lock();defer{lock.unlock()};guard !active else{return false};active=true;return true }
        func leave(){lock.lock();active=false;lock.unlock()}
    }
    private static let admission=Admission()

    // The only production caller supplies the actual archive writer's narrow
    // reader, normal private support root and standard defaults. Isolated
    // suite/support parameters allow synthetic source tests; no provider API.
    static func check(reader: HistoricalArchiveWriter.BackupRecoveryPreviewReader,
                      supportDirectory: URL? = nil, isolatedDefaultsSuite: String? = nil) async -> Self {
        return (await checkReport(reader:reader,supportDirectory:supportDirectory,
            isolatedDefaultsSuite:isolatedDefaultsSuite)).outcome
    }

    static func checkReport(reader: HistoricalArchiveWriter.BackupRecoveryPreviewReader,
                      supportDirectory: URL? = nil, isolatedDefaultsSuite: String? = nil) async -> Report {
        if Task.isCancelled { return Report(.cancelled) }
        guard admission.enter() else { return Report(.alreadyChecking) }
        defer { admission.leave() }
        let liveCancellation=BackupRecoveryReadCancellation()
        let priorCancellation=ChunkedBackupRepository.ReceiptProofCancellation()
        return await withTaskCancellationHandler(operation:{
            func stopped()->Bool {Task.isCancelled || liveCancellation.isCancelled || priorCancellation.isCancelled}
            if stopped(){return Report(.cancelled)}
            guard let receipt=DailyLocalBackup.recordedRecoveryPreviewReceipt(isolatedDefaultsSuite:isolatedDefaultsSuite) else{return Report(.noPriorReceipt)}
            let filename: String
            do {
                guard let selected=try await reader.firstCandidate(cancellation:liveCancellation) else {
                    return Report(stopped() ? .cancelled : .noCandidate)
                }
                filename=selected
            } catch {return Report(stopped() ? .cancelled : .currentUnavailable)}
            // Exactly the current persisted receipt. Inspect the bounded prior
            // DB/raw evidence before holding the live path slot or FD.
            let prior: ChunkedBackupRepository.PriorCaptureEvidence
            do {
                prior=try await DailyLocalBackup.shared.inspectRecordedPriorCaptureForRecoveryPreview(filename:filename,
                    expectedReceipt:receipt,supportDirectory:supportDirectory,isolatedDefaultsSuite:isolatedDefaultsSuite,
                    cancellation:priorCancellation,includeRedactedStage:true)
                guard prior.receipt==receipt.identity,prior.innerCreatedAt==receipt.innerCreatedAt else{
                    return Report(.priorUnavailable,priorStage:.priorRecheck)
                }
            } catch let error as ChunkedBackupRepository.PriorCaptureEvidenceFailure {
                if stopped(){return Report(.cancelled)}
                return Report(error == .insufficientSpace ? .insufficientSpace : .priorUnavailable)
            } catch let detail as ChunkedBackupRepository.PriorEvidenceDiagnostic {
                if stopped(){return Report(.cancelled)}
                return Report(.priorUnavailable,priorStage:detail.stage)
            } catch {return Report(stopped() ? .cancelled : .priorUnavailable)}
            if stopped(){return Report(.cancelled)}
            do {
                let result=try await CaptureWriter.withExistingCaptureReadLeaseAsync(filename:filename) { lease in
                    guard lease.bindsCaptureDirectory(reader.captureDirectory) else {throw ClosedCaptureLease.Failure()}
                    // Fresh exact metadata/registry on the normal serial main DB.
                    let current=try await reader.observe(filename:filename,isolatedDefaultsSuite:isolatedDefaultsSuite,
                        cancellation:liveCancellation)
                    let row=current.database.row
                    guard sameOwnerAndCheckpoint(row,prior:prior,filename:filename) else {throw Hold.mismatch}
                    let first=try lease.readProof(prefixBytes:row.prefixBytes,
                        cancelled:{Task.isCancelled || liveCancellation.isCancelled})
                    guard proofMatches(first,row:row,prior:prior),lease.bindingsMatch(first) else {throw Hold.mismatch}
                    // Recheck that the same recorded prior manifest still exists;
                    // this is not a fresh full repository verification.
                    do {
                        try await DailyLocalBackup.shared.requireRecordedPriorEvidenceManifest(receipt,
                            supportDirectory:supportDirectory,isolatedDefaultsSuite:isolatedDefaultsSuite,cancellation:priorCancellation)
                    } catch {throw Hold.priorChanged}
                    let second=try lease.readProof(prefixBytes:row.prefixBytes,
                        cancelled:{Task.isCancelled || liveCancellation.isCancelled})
                    guard first==second,proofMatches(second,row:row,prior:prior) else {throw Hold.mismatch}
                    let final=try await reader.observe(filename:filename,expected:current,
                        isolatedDefaultsSuite:isolatedDefaultsSuite,cancellation:liveCancellation)
                    // The earlier prior manifest observation predates the
                    // final serial current observation. Never equate an
                    // unchanged receipt with current manifest availability.
                    do {
                        try await DailyLocalBackup.shared.requireRecordedPriorEvidenceManifest(receipt,
                            supportDirectory:supportDirectory,isolatedDefaultsSuite:isolatedDefaultsSuite,cancellation:priorCancellation)
                    } catch is CancellationError { throw CancellationError() }
                    catch { throw Hold.priorChanged }
                    guard final==current,lease.bindingsMatch(first),lease.bindingsMatch(second),
                          lease.bindsCaptureDirectory(reader.captureDirectory) else {throw ClosedCaptureLease.Failure()}
                    guard DailyLocalBackup.recordedRecoveryPreviewReceipt(isolatedDefaultsSuite:isolatedDefaultsSuite)==receipt else {throw Hold.priorChanged}
                    try Task.checkCancellation()
                    return BackupRecoveryPreview.candidate
                }
                return Report(stopped() ? .cancelled : result)
            } catch let hold as Hold {
                if stopped(){return Report(.cancelled)}
                switch hold {
                case .mismatch: return Report(.evidenceMismatch)
                case .priorChanged: return Report(.priorUnavailable,priorStage:.priorRecheck)
                }
            } catch {return Report(stopped() ? .cancelled : .currentUnavailable)}
        },onCancel:{liveCancellation.cancel();priorCancellation.cancel()})
    }

    private static func sameOwnerAndCheckpoint(_ row: HistoryDatabase.CaptureInventoryEntry,
        prior: ChunkedBackupRepository.PriorCaptureEvidence,filename: String)->Bool {
        let archived=prior.archived
        guard let currentSource=row.source,let priorSource=archived.source,
              Data(currentSource.utf8)==Data(priorSource.utf8),
              Data(row.sourceConfidence.utf8)==Data(archived.sourceConfidence.utf8),
              Data(row.filename.utf8)==Data(filename.utf8),Data(archived.filename.utf8)==Data(filename.utf8) else{return false}
        // Both row APIs independently establish their complete ownership and
        // checkpoint predicates. Bind their actual names/source/confidence and
        // exact byte/offset preimages, never infer owner from matching bytes.
        return row.fileSize>0 && row.fileSize==archived.fileSize && row.fileSize==prior.rawBytes &&
            row.retainedBytes==archived.retainedBytes && row.byteOffset==archived.byteOffset &&
            row.decodedOffset==archived.decodedOffset && row.committedOffset==archived.committedOffset &&
            row.prefixBytes>=0 && row.prefixBytes<row.fileSize && archived.prefixBytes==archived.fileSize &&
            archived.prefixSha256==prior.rawSHA256
    }
    private static func proofMatches(_ proof: ExistingCaptureReadProof,row: HistoryDatabase.CaptureInventoryEntry,
        prior:ChunkedBackupRepository.PriorCaptureEvidence)->Bool {
        proof.bytes==row.fileSize && proof.observedPrefixBytes==row.prefixBytes &&
            proof.prefixSha256==row.prefixSha256 && proof.sha256==prior.rawSHA256
    }
}

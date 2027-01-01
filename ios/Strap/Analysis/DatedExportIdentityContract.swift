import Foundation

/// Pure continuity contract for a future private dated export adapter.
/// The observations must come from its held descriptors, actual verified
/// bytes, and real exclusive filesystem operations. This type performs NO
/// reads, writes, protection changes, cleanup, ZIP/receipt verification, or
/// restore; an untrusted path/stat/hash cannot supply that authority.
/// No production export caller is admitted by these values.
enum DatedExportIdentityContract {
    struct Node: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        var valid: Bool { inode != 0 }
    }

    struct FileTime: Equatable, Sendable {
        let seconds: Int64
        let nanoseconds: Int32
        var valid: Bool { nanoseconds >= 0 && nanoseconds < 1_000_000_000 }
    }

    struct FileStamp: Equatable, Sendable {
        let node: Node
        let bytes: Int64
        let modified: FileTime
        let changed: FileTime
        let sha256: String

        var valid: Bool {
            node.valid && bytes >= 0 && modified.valid && changed.valid
                && sha256.utf8.count == 64
                && sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }

        // A real exclusive rename can change ctime. No other identity or
        // content field may be re-blessed merely because a final name exists.
        func sameFileAfterRename(as before: Self) -> Bool {
            valid && before.valid && node == before.node && bytes == before.bytes
                && modified == before.modified && sha256 == before.sha256
        }
    }

    /// The descriptor adapter must distinguish ENOENT from permission, I/O,
    /// symlink, unknown file type, or failed identity lookup.
    enum Entry: Equatable, Sendable {
        case absent
        case present(Node)
        case unavailable
    }

    struct CopyObservation: Equatable, Sendable {
        let support: Node
        let reservation: Node
        let directory: Node
        let files: [String: FileStamp]
        // Aggregate observations from the actual native adapter, not settings
        // assumed from ancestors or a claim that a simulator protects data.
        let protectionVerified: Bool
        let backupExclusionVerified: Bool

        var valid: Bool {
            guard support.valid,reservation.valid,directory.valid,
                  support != reservation,support != directory,reservation != directory,
                  protectionVerified,backupExclusionVerified,
                  files.count <= 100_000,(files["manifest.json"]?.bytes ?? 0)>0,
                  (files["history.sqlite"]?.bytes ?? 0)>=512,
                  (files["persisted-records.plist"]?.bytes ?? 0)>0 else {
                return false
            }
            var folded=Set<String>()
            var nodes=Set<NodeKey>()
            for (path,file) in files {
                guard ChunkedBackupRepository.isSafe(path),file.valid,
                      path.utf8.count <= 4096,
                      !path.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}),
                      folded.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                      file.node != support,file.node != reservation,file.node != directory,
                      nodes.insert(.init(device:file.node.device,inode:file.node.inode)).inserted else { return false }
            }
            return true
        }

        private struct NodeKey: Hashable {
            let device: UInt64
            let inode: UInt64
        }
    }

    /// Nonpublished full-copy scope. This state machine does not remove any
    /// files. Completion is accepted ONLY after the descriptor adapter has
    /// observed the same scoped copy after the consumer, and then confirmed
    /// that its exact owned reservation was removed without a replacement.
    struct CopyLease: Sendable {
        private enum Phase: Equatable, Sendable { case pinned, consuming, rechecked, completed, held }
        private let receipt: DailyLocalBackup.VerifiedReceipt
        private let expected: CopyObservation
        private var phase: Phase = .pinned

        init?(receipt: DailyLocalBackup.VerifiedReceipt, verifiedCopy: CopyObservation) {
            guard receipt.valid,verifiedCopy.valid else { return nil }
            self.receipt=receipt
            expected=verifiedCopy
        }

        private mutating func hold() -> Bool { phase = .held;return false }
        mutating func cancel() { if phase != .completed { phase = .held } }

        /// The adapter reads fresh observations only from the original pinned
        /// scope; this method cannot enroll a new directory or file identity.
        mutating func enterConsumer(observed: CopyObservation,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> Bool {
            guard phase == .pinned,!cancelled,currentReceipt==receipt,observed==expected else { return hold() }
            phase = .consuming
            return true
        }

        mutating func recheckAfterConsumer(observed: CopyObservation,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> Bool {
            guard phase == .consuming,!cancelled,currentReceipt==receipt,observed==expected else { return hold() }
            phase = .rechecked
            return true
        }

        /// These are verified fd-relative absence observations AFTER exact
        /// owned cleanup, never permission to delete an entry or follow a path.
        mutating func acceptCleanupObservation(support: Node,reservation: Entry,destination: Entry,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> Bool {
            guard phase == .rechecked,!cancelled,currentReceipt==receipt,support==expected.support,
                  reservation == .absent,destination == .absent else { return hold() }
            phase = .completed
            return true
        }
    }

    struct ArchiveCreation: Equatable, Sendable {
        let operationID: UUID
        let partialParent: Node
        let partialName: String
        // From the actual exclusive creator's descriptor, NOT a later lstat
        // of whatever file a callback has placed at partialName.
        let createdFile: Node
        let finalParent: Node
        let finalName: String

        var valid: Bool {
            partialParent.valid && createdFile.valid && finalParent.valid
                && createdFile != partialParent && createdFile != finalParent
                && Self.safeComponent(partialName) && Self.safeComponent(finalName)
                && (partialParent != finalParent || partialName != finalName)
        }

        private static func safeComponent(_ name: String) -> Bool {
            !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
                && !name.contains("/") && !name.contains("\\")
                && name.utf8.allSatisfy { (33...126).contains($0) }
        }
    }

    struct ArchiveObservation: Equatable, Sendable {
        let parent: Node
        let name: String
        let regularFile: FileStamp
    }

    /// Final continuity only: the caller must have already proved actual
    /// package encoding, full decoded files and the receipt separately.
    /// Never label an output verified from a newly opened path/digest alone.
    struct ArchiveContinuity: Equatable, Sendable {
        let operationID: UUID
        let receipt: DailyLocalBackup.VerifiedReceipt
        let published: ArchiveObservation
    }

    struct ArchiveBoundary: Sendable {
        private enum Phase: Equatable, Sendable { case reserved, sealed, renameAdmitted, published, completed, held }
        private let creation: ArchiveCreation
        private let receipt: DailyLocalBackup.VerifiedReceipt
        private var phase: Phase = .reserved
        private var sealed: ArchiveObservation?
        private var published: ArchiveObservation?

        init?(creation: ArchiveCreation,receipt: DailyLocalBackup.VerifiedReceipt) {
            guard creation.valid,receipt.valid else { return nil }
            self.creation=creation
            self.receipt=receipt
        }

        private mutating func hold() -> Bool { phase = .held;return false }
        mutating func cancel() { if phase != .completed { phase = .held } }

        /// Supply ONLY the original created regular descriptor's observation,
        /// after the encoded and decoded archive verification has succeeded.
        mutating func sealVerifiedPartial(_ observed: ArchiveObservation,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> Bool {
            guard phase == .reserved,!cancelled,currentReceipt==receipt,
                  observed.parent==creation.partialParent,observed.name==creation.partialName,
                  observed.regularFile.valid,observed.regularFile.bytes>0,
                  observed.regularFile.node==creation.createdFile else { return hold() }
            sealed=observed
            phase = .sealed
            return true
        }

        /// The adapter performs the exclusive descriptor-relative move with
        /// no arbitrary callbacks between this recheck and the actual rename.
        mutating func admitExclusiveRename(_ observed: ArchiveObservation,destination: Entry,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> Bool {
            guard phase == .sealed,!cancelled,currentReceipt==receipt,
                  let sealed,observed==sealed,destination == .absent else { return hold() }
            phase = .renameAdmitted
            return true
        }

        mutating func observeExclusiveRename(succeeded: Bool,source: Entry,published observed: ArchiveObservation,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> Bool {
            guard phase == .renameAdmitted,!cancelled,currentReceipt==receipt,succeeded,source == .absent,
                  let sealed,observed.parent==creation.finalParent,observed.name==creation.finalName,
                  observed.regularFile.sameFileAfterRename(as:sealed.regularFile) else { return hold() }
            published=observed
            phase = .published
            return true
        }

        /// Only the already frozen published observation is accepted after
        /// every arbitrary callback. No new identity may be minted here.
        /// No arbitrary callback follows the final positive check on the
        /// adapter's success path.
        mutating func finishAfterCallbacks(_ observed: ArchiveObservation,
            currentReceipt: DailyLocalBackup.VerifiedReceipt,cancelled: Bool) -> ArchiveContinuity? {
            guard phase == .published,!cancelled,currentReceipt==receipt,
                  let published,observed==published else { _=hold();return nil }
            phase = .completed
            return .init(operationID:creation.operationID,receipt:receipt,published:published)
        }
    }
}

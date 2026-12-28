import Foundation

/// Private verification scope for a manual backup. It is not serialized into
/// export preferences or shared as device identity. Untagged legacy files are
/// still preserved as evidence, never asserted to be source-verified.
struct BackupCaptureVerification: Sendable {
    enum Reason: String {
        case metadataPending, metadataRejected, metadataJournalUnavailable, unverifiedCapture, changedDuringExport
    }

    struct Failure: LocalizedError {
        let reason: Reason
        var errorDescription: String? {
            switch reason {
            case .metadataPending:
                return "Backup not verified: capture source or checkpoint metadata remains unresolved. Retry after sync is idle. Original data is unchanged."
            case .metadataRejected:
                return "Backup not verified: a retained capture has unresolved ownership or prefix evidence. Verified recovery is needed; original evidence is preserved."
            case .metadataJournalUnavailable:
                return "Backup not verified: capture metadata verification could not be saved. Original data is unchanged."
            case .unverifiedCapture:
                return "Backup not verified: required capture ownership or checkpoint evidence is incomplete. Original data is unchanged."
            case .changedDuringExport:
                return "Capture data changed during backup verification. Retry after sync is idle. Original data is unchanged."
            }
        }
    }

    struct Required: Equatable, Sendable {
        let sourceDigest: String
        let bytes: Int64
        let sha256: String
    }

    static let trustedConfidences: Set<String> = [
        "explicit_runtime", "verified_registry", "owner_confirmed_same_band", "verified_payload_anchor"
    ]
    // Existing manual ZIP entry limit bounds this lightweight inventory.
    private static let maximumFiles = StrapBackup.manualZIPMaxEntries
    private let required: [String: Required]
    private let legacy: Set<String>

    /// Already inventoried, verified top-level captures only. This is a logical
    /// byte estimate, not an assertion about physical copy allocation (APFS
    /// cloning/deduplication may reduce it). No second capture enumeration.
    var knownRequiredCaptureBytes: UInt64? {
        var total: UInt64 = 0
        for file in required.values {
            guard let bytes = UInt64(exactly: file.bytes) else { return nil }
            let (next, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }

    private static func digestValid(_ value: String) -> Bool {
        value.utf8.count == 64
            && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Exact durable runtime rejection messages already written by HistoryDatabase.
    /// They remain negative provenance evidence when a separate issue receipt
    /// could not be persisted before restart. Never clear these raw diagnostics.
    static func hasRejectedProvenanceError(_ error: String?) -> Bool {
        switch error {
        case "Conflicting capture source registration rejected",
             "Conflicting capture source checkpoint rejected",
             "Capture prefix changed at same length": return true
        default: return false
        }
    }

    private static func rejectKnownProvenanceError(_ entry: HistoryDatabase.CaptureInventoryEntry?) throws {
        if hasRejectedProvenanceError(entry?.lastError) {
            throw Failure(reason: .metadataRejected)
        }
    }

    private static func verifiedRequirement(entry: HistoryDatabase.CaptureInventoryEntry?,
                                            registrySource: String?, bytes: Int64) throws -> Required {
        try rejectKnownProvenanceError(entry)
        guard let entry, let source = entry.source,
              HistoryDatabase.isValidCaptureSource(source),
              registrySource == nil || registrySource == source,
              trustedConfidences.contains(entry.sourceConfidence),
              bytes > 0, entry.fileSize == bytes, entry.prefixBytes == bytes,
              entry.byteOffset >= 0, entry.byteOffset <= bytes,
              entry.committedOffset >= 0, entry.committedOffset <= bytes,
              entry.decodedOffset >= entry.committedOffset,
              entry.decodedOffset >= entry.byteOffset, entry.decodedOffset <= bytes,
              entry.retainedBytes >= 0, entry.retainedBytes <= bytes,
              let digest = entry.prefixSha256, digestValid(digest) else {
            throw Failure(reason: .unverifiedCapture)
        }
        return Required(sourceDigest: HistoryDatabase.backupCaptureDigest(source),
                        bytes: bytes, sha256: digest)
    }

    /// A bounded inventory of the present top-level canonical capture files.
    /// Do not hash live, mutable files while owning the serial archive queue.
    /// The already-computed digest of the copied file is compared at publication.
    static func prepare(directory: URL?, database: HistoryDatabase,
                        registry: [String: String]) throws -> Self {
        var required: [String: Required] = [:]
        var legacy: Set<String> = []
        guard let directory else { return Self(required: required, legacy: legacy) }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard (attributes[.type] as? FileAttributeType) == .typeDirectory else {
                throw Failure(reason: .unverifiedCapture)
            }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            // A genuinely absent capture directory is valid for a new archive.
            // Do not confuse a permission/IO error with an empty directory.
            return Self(required: required, legacy: legacy)
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var enumerationFailed = false
        guard let files = FileManager.default.enumerator(at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
            errorHandler: { _, _ in enumerationFailed = true; return false }) else {
            throw Failure(reason: .unverifiedCapture)
        }
        for case let file as URL in files where CaptureRecord.supports(file) {
            let name = file.lastPathComponent
            guard HistoryDatabase.isValidCaptureFilename(name),
                  required.count + legacy.count < maximumFiles else {
                throw Failure(reason: .unverifiedCapture)
            }
            let values = try file.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize else {
                throw Failure(reason: .unverifiedCapture)
            }
            let entry = try database.captureInventoryEntry(filename: name)
            let source = registry[name]
            if source != nil || entry?.source != nil {
                required[name] = try verifiedRequirement(entry: entry, registrySource: source, bytes: Int64(size))
            } else {
                // A genuinely legacy/unattributed capture can still travel as
                // evidence; no source is invented to make it recoverable.
                legacy.insert(name)
            }
        }
        guard !enumerationFailed else { throw Failure(reason: .unverifiedCapture) }
        return Self(required: required, legacy: legacy)
    }

    /// Verify the actual copied archive, not the live preflight database. Required
    /// files must still have the same verified source/prefix and manifest digest.
    /// A newly captured, locally known file must also have durable source/prefix
    /// in the copied database; a new unknown file is not assumed to be legacy.
    func verifyCopiedFiles(_ files: [PersistenceDiagnostics.FileRecord],
                           database: HistoryDatabase?, registry: [String: String],
                           checkCancellation: () throws -> Void) throws {
        var seen: Set<String> = []
        for file in files {
            try checkCancellation()
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard components.count == 2, components[0] == "captures",
                  CaptureRecord.supports(URL(fileURLWithPath: String(components[1]))) else { continue }
            let name = String(components[1])
            guard HistoryDatabase.isValidCaptureFilename(name),
                  seen.count < Self.maximumFiles, seen.insert(name).inserted else {
                throw Failure(reason: .unverifiedCapture)
            }
            let source = registry[name]
            let entry = try database?.backupCaptureInventoryEntry(filename: name,
                requiresCurrentSchema: required[name] != nil || source != nil)
            try Self.rejectKnownProvenanceError(entry)
            if let expected = required[name] {
                let actual = try Self.verifiedRequirement(entry: entry, registrySource: source, bytes: Int64(file.bytes))
                guard actual == expected, file.sha256 == expected.sha256 else {
                    throw Failure(reason: .changedDuringExport)
                }
            } else if source != nil || entry?.source != nil {
                let actual = try Self.verifiedRequirement(entry: entry, registrySource: source, bytes: Int64(file.bytes))
                guard file.sha256 == actual.sha256 else { throw Failure(reason: .changedDuringExport) }
            } else if !legacy.contains(name) {
                throw Failure(reason: .changedDuringExport)
            }
        }
        guard required.keys.allSatisfy({ seen.contains($0) }),
              legacy.allSatisfy({ seen.contains($0) }) else {
            throw Failure(reason: .changedDuringExport)
        }
    }

    /// Scheduled or generic offline writers have no live capture fence. Known
    /// canonical runtime files nevertheless require an exact full copied
    /// checkpoint: restore may attribute the entire copied file, so a valid
    /// shorter prefix cannot certify appended bytes. Genuinely legacy unknown
    /// or prefixless evidence retains its existing compatibility semantics.
    /// Passive-live subdirectory files remain diagnostic-only.
    static func verifyKnownCopiedFiles(_ files: [PersistenceDiagnostics.FileRecord],
                                       database: HistoryDatabase?,
                                       registry: [String: String],
                                       checkCancellation: () throws -> Void) throws {
        for file in files {
            try checkCancellation()
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard components.count == 2, components[0] == "captures",
                  CaptureRecord.supports(URL(fileURLWithPath: String(components[1]))) else { continue }
            let name = String(components[1])
            guard HistoryDatabase.isValidCaptureFilename(name) else {
                throw Failure(reason: .unverifiedCapture)
            }
            let expectedSource = registry[name]
            let entry = try database?.backupCaptureInventoryEntry(filename: name,
                requiresCurrentSchema: expectedSource != nil)
            try rejectKnownProvenanceError(entry)
            // A runtime registry assertion needs a durable matching owner and
            // checkpoint. Preserve older prefixless files without such a
            // runtime assertion as legacy evidence, not a new certified source.
            let hasPrefixEvidence = entry.map { $0.prefixBytes != 0 || $0.prefixSha256 != nil } ?? false
            guard expectedSource != nil || (entry?.source != nil && hasPrefixEvidence) else {
                continue
            }
            let actual = try verifiedRequirement(entry: entry, registrySource: expectedSource,
                                                 bytes: Int64(file.bytes))
            guard file.sha256 == actual.sha256 else { throw Failure(reason: .changedDuringExport) }
        }
    }
}

import Foundation
import CryptoKit

/// Phase A only: a bounded, deterministic proposal for restore-origin raw
/// placement. No file IO, registry access, database mutation, or admission
/// authority. An eventual activation transaction must independently revalidate
/// every observation (including exact source/destination identity and ancestry).
enum RestoreCaptureOriginPlanner {
    enum Failure: Error, Equatable, Sendable {
        case unsupportedInventory, malformedInventory, capacity, malformedManifest
        case ambiguousPath, unverifiedSource, missingInertReceipt
    }

    static let maxFiles = 100_000
    // Bound the aggregate logical observations, including repeated/nested
    // local proof records and origin receipts, not just each collection alone.
    static let maxInputRecords = maxFiles * 4
    static let maxTextBytes = 32 * 1024 * 1024
    static let namespace = "restore-unproven-v1"
    static let legacyColumns: Set<String> = [
        "filename", "source", "source_confidence", "file_size", "modified_unix",
        "byte_offset", "v18_complete", "revision_complete", "status",
        "attempted_records", "valid_records", "newly_inserted_records", "exact_duplicates",
        "cross_transport_duplicates", "conflicting_payloads", "rejected_records",
        "failed_transactions", "unattributed_records", "durably_persisted_records",
        "last_error", "updated_unix"
    ]
    static let addedColumns: Set<String> = [
        "retained_bytes", "prefix_bytes", "prefix_sha256", "decoded_offset",
        "committed_offset", "anchor_checked_revision_count"
    ]
    static let currentColumns = legacyColumns.union(addedColumns)

    enum Schema: Equatable, Sendable {
        case absent, predecessor(Set<String>), current
        static func known(_ columns: Set<String>?) throws -> Self {
            guard let columns else { return .absent }
            guard columns.count <= RestoreCaptureOriginPlanner.currentColumns.count,
                  RestoreCaptureOriginPlanner.legacyColumns.isSubset(of: columns),
                  columns.isSubset(of: RestoreCaptureOriginPlanner.currentColumns) else {
                throw Failure.unsupportedInventory
            }
            return columns == RestoreCaptureOriginPlanner.currentColumns ? .current : .predecessor(columns)
        }
        var columns: Set<String> {
            switch self {
            case .absent: return []
            case let .predecessor(columns): return columns
            case .current: return RestoreCaptureOriginPlanner.currentColumns
            }
        }
    }

    // Deliberately retain missing predecessor columns separately from SQL NULL
    // or a real zero. This is descriptive metadata, never a new source claim.
    struct PriorRow: Codable, Equatable, Sendable {
        var filename: String
        var source: String?
        var confidence: String
        var fileSize: Int64
        var modifiedUnix: Double
        var byteOffset: Int64
        var status: String
        var lastError: String?
        var retainedBytes: Int64?
        var prefixBytes: Int64?
        var prefixSHA256: String?
        var decodedOffset: Int64?
        var committedOffset: Int64?
    }

    struct Census: Equatable, Sendable {
        let schema: Schema
        let authorityJournalClear: Bool
        let rows: [PriorRow]
    }

    // Exact SELECT projection shared with the private read-only adapter.
    // Every variable-length value is bounded INSIDE SQLite before materializing
    // it in Swift. Its independent original type prevents NULL/error conflation.
    enum FieldKind: Sendable {
        case text(Int), integer, real
    }
    struct Field: Sendable {
        let name: String
        let kind: FieldKind
    }
    static let fields: [Field] = [
        .init(name: "filename", kind: .text(255)),
        .init(name: "source", kind: .text(128)),
        .init(name: "source_confidence", kind: .text(128)),
        .init(name: "file_size", kind: .integer),
        .init(name: "modified_unix", kind: .real),
        .init(name: "byte_offset", kind: .integer),
        .init(name: "status", kind: .text(128)),
        .init(name: "last_error", kind: .text(4096)),
        .init(name: "retained_bytes", kind: .integer),
        .init(name: "prefix_bytes", kind: .integer),
        .init(name: "prefix_sha256", kind: .text(64)),
        .init(name: "decoded_offset", kind: .integer),
        .init(name: "committed_offset", kind: .integer)
    ]
    static func projectionSQL(_ schema: Schema) throws -> String {
        guard schema != .absent, try Schema.known(schema.columns) == schema else {
            throw Failure.unsupportedInventory
        }
        let columns = fields.flatMap { field -> [String] in
            guard schema.columns.contains(field.name) else { return ["'absent'", "NULL"] }
            let n = field.name
            let predicate: String
            switch field.kind {
            case let .text(limit):
                predicate = "typeof(\(n))='text' AND length(CAST(\(n) AS BLOB))<=\(limit)"
            case .integer: predicate = "typeof(\(n))='integer'"
            case .real: predicate = "typeof(\(n)) IN ('integer','real')"
            }
            return ["typeof(\(n))", "CASE WHEN \(predicate) THEN \(n) ELSE NULL END"]
        }
        return "SELECT " + columns.joined(separator: ", ") + " FROM main.capture_inventory LIMIT \(maxFiles + 1)"
    }

    struct Identity: Equatable, Sendable {
        let bytes: Int64
        let sha256: String
    }
    /// Evidence supplied by the eventual verified private-file reader. Neither
    /// an existing path nor the manifest's claimed identity alone is sufficient.
    struct StableFile: Equatable, Sendable {
        let identity: Identity
        let modifiedUnix: Double
        let closed: Bool
    }
    struct InputFile: Equatable, Sendable {
        let path: String
        let manifest: Identity
        let verifiedPrivateCopy: StableFile?
    }
    enum LocalFile: Equatable, Sendable {
        case absent, observed(StableFile), unavailable
    }
    enum LocalOwner: Equatable, Sendable {
        case absent, observed(PriorRow, completeSchema: Bool, authorityJournalClear: Bool), unavailable
    }
    enum Registry: Equatable, Sendable {
        case absent, present(String), unavailable
    }
    enum LocalAliases: Equatable, Sendable {
        case clear, conflicting, unavailable
    }
    struct Local: Equatable, Sendable {
        let file: LocalFile
        let owner: LocalOwner
        let registry: Registry
        // An exhaustive, independently observed basename/path alias census
        // across all four locator layouts and registry case aliases.
        let aliases: LocalAliases
    }
    // An already quarantined file must carry its original identity binding.
    // This is not a live owner receipt and contains no source/device identity.
    struct InertReceipt: Equatable, Sendable {
        let originalPath: String
        let originalManifestSHA256: String
        let raw: Identity
        let fileID: String
        let originID: String
    }
    enum Reason: Equatable, Sendable {
        case historicalProofMissing, basenameAlias, localEvidenceUnavailable
        case localConflict
    }
    enum Disposition: Equatable, Sendable {
        case unrelated // ordinary other nested captures; no owner admission
        case eligibleNewCanonical
        case eligibleExistingCanonical // existing exact immutable local bytes; no overwrite
        case quarantine(Reason)
        case retainInert
    }
    struct Proposed: Equatable, Sendable {
        let sourcePath: String
        let targetPath: String
        let disposition: Disposition
        let historical: PriorRow? // descriptive, non-authoritative; never diagnostic output
        let inertReceipts: [InertReceipt]
    }

    static func digestValid(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func safeComponent(_ value: String) -> Bool {
        let b = value.utf8
        return !b.isEmpty && b.count <= 255 && b.allSatisfy { (32...126).contains($0) }
            && value != "." && value != ".." && value.first != " " && value.last != " "
            && value.last != "." && !value.contains("/") && !value.contains("\\") && !value.contains(":")
    }
    private static func pathComponents(_ path: String) throws -> [String] {
        guard path.utf8.count <= 1024 else { throw Failure.malformedManifest }
        let p = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 2, p.count <= 16, p.allSatisfy(safeComponent), p[0] == "captures" else {
            throw Failure.malformedManifest
        }
        return p
    }
    // Every entry in this set represents a file, not a directory. Reject
    // prefix aliases before proposing any placement, including mixed-case
    // file/parent combinations on a case-insensitive filesystem.
    static func rejectParentFileConflicts(_ caseFoldedPaths: Set<String>) throws {
        try rejectParentFileConflicts(caseFoldedPaths, cancelled: { false })
    }
    static func rejectParentFileConflicts(_ caseFoldedPaths: Set<String>, cancelled: () -> Bool) throws {
        for path in caseFoldedPaths {
            if cancelled() { throw CancellationError() }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            var prefix = ""
            for component in parts.dropLast() {
                prefix += (prefix.isEmpty ? "" : "/") + String(component)
                guard !caseFoldedPaths.contains(prefix) else { throw Failure.ambiguousPath }
            }
        }
    }
    // Exact basename lookup layouts currently used by HistoryDatabase.
    // All four participate in alias detection even if ordinary replay only
    // scans the direct root and passive-live. Other nested files are untouched.
    static func replayVisibleBasename(_ path: String) throws -> String? {
        let p = try pathComponents(path)
        guard let name = p.last,
              ["jsonl", "strapcap"].contains((name as NSString).pathExtension.lowercased()) else { return nil }
        let parent = Array(p.dropLast())
        let known = [["captures"], ["captures", "passive-live"],
                     ["captures", "aptures"], ["captures", "aptures", "passive-live"]]
        guard known.contains(parent.map { $0.lowercased() }) else { return nil }
        guard known.contains(parent) else { throw Failure.ambiguousPath }
        return name
    }

    private static func frame(_ domain: String, _ fields: [String]) -> Data {
        var b = Data(domain.utf8)
        b.append(0)
        for field in fields {
            let bytes = Data(field.utf8)
            b.append(contentsOf: String(bytes.count).utf8)
            b.append(0x3A)
            b.append(bytes)
        }
        return b
    }
    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func inertReceipt(path: String, identity: Identity, originalManifestSHA256: String) throws -> InertReceipt {
        guard try replayVisibleBasename(path) != nil, identity.bytes >= 0, digestValid(identity.sha256),
              digestValid(originalManifestSHA256) else { throw Failure.malformedManifest }
        let id = hash(frame("strap.restore-unproven.file.v1", [path, String(identity.bytes), identity.sha256]))
        let origin = hash(frame("strap.restore-unproven.origin.v1", [originalManifestSHA256, id]))
        return .init(originalPath: path, originalManifestSHA256: originalManifestSHA256,
                     raw: identity, fileID: id, originID: origin)
    }
    static func inertPath(_ receipt: InertReceipt) -> String {
        let ext = (receipt.originalPath as NSString).pathExtension.lowercased()
        return "captures/\(namespace)/\(receipt.fileID)/capture.\(ext)"
    }

    private static func sameSource(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }
    private static func validSource(_ source: String) -> Bool {
        !source.isEmpty && source.utf8.count <= 128 && !source.utf8.contains(0)
    }
    private static func stable(_ file: StableFile, matching identity: Identity) -> Bool {
        file.closed && file.modifiedUnix.isFinite && file.identity == identity
    }
    private static func positive(_ row: PriorRow, identity: Identity, fullSchema: Bool,
                                 journalClear: Bool, file: StableFile) -> Bool {
        let trusted = ["explicit_runtime", "verified_registry", "owner_confirmed_same_band", "verified_payload_anchor"]
        guard fullSchema, journalClear, identity.bytes > 0, row.lastError == nil,
              let source = row.source, validSource(source), trusted.contains(row.confidence),
              row.modifiedUnix.isFinite, row.fileSize == identity.bytes,
              row.prefixBytes == identity.bytes, row.prefixSHA256 == identity.sha256,
              let retained = row.retainedBytes, retained >= 0, retained <= identity.bytes,
              let decoded = row.decodedOffset, let committed = row.committedOffset,
              row.byteOffset >= 0, committed >= 0, decoded >= committed, decoded >= row.byteOffset,
              decoded <= identity.bytes, stable(file, matching: identity) else { return false }
        if row.confidence == "owner_confirmed_same_band" {
            guard row.modifiedUnix > 0, abs(row.modifiedUnix - file.modifiedUnix) <= 0.001 else { return false }
        }
        return true
    }
    private static func cleanUnowned(_ row: PriorRow) -> Bool {
        row.source == nil && row.confidence == "unattributed" && row.lastError == nil
            && row.prefixBytes == 0 && row.prefixSHA256 == nil
    }

    // One budget covers all logical strings even when Swift's copy-on-write
    // storage happens to share their allocation. Nothing qualified/unqualified
    // is excluded merely because a later disposition will not use it.
    struct InputBudget {
        private var recordsRemaining = RestoreCaptureOriginPlanner.maxInputRecords
        private var textRemaining = RestoreCaptureOriginPlanner.maxTextBytes

        mutating func records(_ count: Int = 1) throws {
            guard count >= 0, count <= recordsRemaining else { throw Failure.capacity }
            recordsRemaining -= count
        }
        mutating func text(_ value: String) throws {
            let bytes = value.utf8.count
            guard bytes <= textRemaining else { throw Failure.capacity }
            textRemaining -= bytes
        }
        mutating func row(_ row: PriorRow) throws {
            guard RestoreCaptureOriginPlanner.safeComponent(row.filename) else { throw Failure.malformedInventory }
            try text(row.filename)
            let values: [(String?, Int)] = [
                (row.source, 128), (row.confidence, 128), (row.status, 128),
                (row.lastError, 4096), (row.prefixSHA256, 64)
            ]
            for (value, limit) in values {
                if let value {
                    guard value.utf8.count <= limit, !value.utf8.contains(0) else {
                        throw Failure.malformedInventory
                    }
                    try text(value)
                }
            }
        }
        mutating func identity(_ identity: Identity, invalid: Failure) throws {
            guard identity.bytes >= 0, RestoreCaptureOriginPlanner.digestValid(identity.sha256) else { throw invalid }
            try text(identity.sha256)
        }
        mutating func receipt(_ receipt: InertReceipt) throws {
            guard receipt.originalPath.utf8.count <= 1024,
                  RestoreCaptureOriginPlanner.digestValid(receipt.originalManifestSHA256),
                  RestoreCaptureOriginPlanner.digestValid(receipt.fileID),
                  RestoreCaptureOriginPlanner.digestValid(receipt.originID) else { throw Failure.missingInertReceipt }
            try identity(receipt.raw, invalid: .missingInertReceipt)
            try text(receipt.originalPath)
            try text(receipt.originalManifestSHA256)
            try text(receipt.fileID)
            try text(receipt.originID)
        }
    }

    static func plan(files: [InputFile], census: Census, locals: [String: Local],
                     existingInert: [String: [InertReceipt]], manifestSHA256: String) throws -> [Proposed] {
        try plan(files: files, census: census, locals: locals, existingInert: existingInert,
                 manifestSHA256: manifestSHA256, cancelled: { false })
    }
    static func plan(files: [InputFile], census: Census, locals: [String: Local],
                     existingInert: [String: [InertReceipt]], manifestSHA256: String,
                     cancelled: () -> Bool) throws -> [Proposed] {
        if cancelled() { throw CancellationError() }
        guard files.count <= maxFiles, census.rows.count <= maxFiles, locals.count <= maxFiles,
              existingInert.count <= maxFiles else { throw Failure.capacity }
        guard digestValid(manifestSHA256), try Schema.known(census.schema == .absent ? nil : census.schema.columns) == census.schema,
              census.schema != .absent || census.rows.isEmpty else { throw Failure.malformedInventory }

        var budget = InputBudget()
        try budget.records(files.count)
        try budget.records(census.rows.count)
        try budget.records(locals.count)
        try budget.records(existingInert.count)
        try budget.text(manifestSHA256)
        for column in census.schema.columns { try budget.text(column) }

        var seenPaths = Set<String>()
        var basenameCounts = [String: Int]()
        var identities = [String: InputFile]()
        for file in files {
            if cancelled() { throw CancellationError() }
            _ = try pathComponents(file.path)
            try budget.text(file.path)
            try budget.identity(file.manifest, invalid: .malformedManifest)
            if let copied = file.verifiedPrivateCopy {
                try budget.records()
                try budget.identity(copied.identity, invalid: .unverifiedSource)
            }
            guard seenPaths.insert(file.path.lowercased()).inserted else { throw Failure.ambiguousPath }
            identities[file.path] = file
            if let name = try replayVisibleBasename(file.path) { basenameCounts[name.lowercased(), default: 0] += 1 }
        }
        try rejectParentFileConflicts(seenPaths, cancelled: cancelled)

        var rowsByName = [String: PriorRow]()
        var rowNames = [String: Int]()
        for row in census.rows {
            if cancelled() { throw CancellationError() }
            try budget.row(row)
            guard rowsByName.updateValue(row, forKey: row.filename) == nil else { throw Failure.malformedInventory }
            rowNames[row.filename.lowercased(), default: 0] += 1
        }

        // Local observations are keyed only by real replay-visible input
        // files. Charge every supplied observation, not only positive ones.
        for (path, local) in locals {
            if cancelled() { throw CancellationError() }
            _ = try pathComponents(path)
            guard identities[path] != nil, try replayVisibleBasename(path) != nil else {
                throw Failure.malformedInventory
            }
            try budget.text(path)
            if case let .observed(file) = local.file {
                try budget.records()
                try budget.identity(file.identity, invalid: .malformedInventory)
            }
            if case let .observed(row, _, _) = local.owner {
                try budget.records()
                try budget.row(row)
            }
            if case let .present(source) = local.registry {
                try budget.records()
                guard validSource(source) else { throw Failure.malformedInventory }
                try budget.text(source)
            }
        }
        var receiptCount = 0
        for (path, receipts) in existingInert {
            if cancelled() { throw CancellationError() }
            _ = try pathComponents(path)
            guard identities[path] != nil, path.hasPrefix("captures/" + namespace + "/") else {
                throw Failure.missingInertReceipt
            }
            try budget.text(path)
            guard !receipts.isEmpty else { throw Failure.missingInertReceipt }
            guard receipts.count <= maxFiles - receiptCount else { throw Failure.capacity }
            receiptCount += receipts.count
            try budget.records(receipts.count)
            for receipt in receipts {
                if cancelled() { throw CancellationError() }
                try budget.receipt(receipt)
            }
        }
        var result = [Proposed]()
        for file in files.sorted(by: { $0.path < $1.path }) {
            if cancelled() { throw CancellationError() }
            let parts = try pathComponents(file.path)
            if parts[1].lowercased() == namespace {
                guard parts[1] == namespace, let existing = existingInert[file.path], !existing.isEmpty,
                      let proof = file.verifiedPrivateCopy, stable(proof, matching: file.manifest) else {
                    throw Failure.missingInertReceipt
                }
                var identifiers = Set<String>()
                for receipt in existing {
                    if cancelled() { throw CancellationError() }
                    guard receipt.raw == file.manifest,
                          try inertReceipt(path: receipt.originalPath, identity: receipt.raw,
                                           originalManifestSHA256: receipt.originalManifestSHA256) == receipt,
                          inertPath(receipt) == file.path,
                          identifiers.insert(receipt.originID).inserted else { throw Failure.missingInertReceipt }
                }
                result.append(.init(sourcePath: file.path, targetPath: file.path, disposition: .retainInert,
                                    historical: nil, inertReceipts: existing.sorted { $0.originID < $1.originID }))
                continue
            }
            guard let name = try replayVisibleBasename(file.path) else {
                result.append(.init(sourcePath: file.path, targetPath: file.path, disposition: .unrelated,
                                    historical: nil, inertReceipts: []))
                continue
            }
            guard let sourceCopy = file.verifiedPrivateCopy, stable(sourceCopy, matching: file.manifest) else {
                throw Failure.unverifiedSource
            }
            let row = rowsByName[name]
            func quarantine(_ reason: Reason) throws -> Proposed {
                let receipt = try inertReceipt(path: file.path, identity: file.manifest, originalManifestSHA256: manifestSHA256)
                let path = inertPath(receipt)
                // Same deterministic target already provided by the source
                // archive requires the explicit already-inert receipt path;
                // never let two source records silently overwrite each other.
                guard identities[path] == nil else { throw Failure.ambiguousPath }
                return .init(sourcePath: file.path, targetPath: path, disposition: .quarantine(reason),
                             historical: row, inertReceipts: [receipt])
            }
            let folded = name.lowercased()
            guard basenameCounts[folded] == 1, (rowNames[folded] ?? 0) <= 1,
                  row != nil || rowNames[folded] == nil else {
                result.append(try quarantine(.basenameAlias)); continue
            }
            let ext = (name as NSString).pathExtension
            guard ["jsonl", "strapcap"].contains(ext), let row, let owner = row.source,
                  positive(row, identity: file.manifest, fullSchema: census.schema == .current,
                           journalClear: census.authorityJournalClear, file: sourceCopy) else {
                result.append(try quarantine(.historicalProofMissing)); continue
            }
            guard let local = locals[file.path] else {
                result.append(try quarantine(.localEvidenceUnavailable)); continue
            }
            guard local.aliases == .clear else {
                result.append(try quarantine(local.aliases == .conflicting ? .localConflict : .localEvidenceUnavailable))
                continue
            }
            switch local.registry {
            case .absent: break
            case let .present(other) where validSource(other) && sameSource(other, owner): break
            case .unavailable:
                result.append(try quarantine(.localEvidenceUnavailable)); continue
            default: result.append(try quarantine(.localConflict)); continue
            }
            func localProof(_ file: StableFile) -> Bool {
                switch local.owner {
                case .absent: return local.registry == .absent
                case let .observed(old, complete, clear):
                    guard safeComponent(old.filename), sameSource(old.filename, name), complete, clear else { return false }
                    if cleanUnowned(old) {
                        guard local.registry == .absent, old.fileSize == file.identity.bytes,
                              let retained = old.retainedBytes, retained >= 0, retained <= old.fileSize,
                              let decoded = old.decodedOffset, let committed = old.committedOffset,
                              committed >= 0, old.byteOffset >= 0, decoded >= committed,
                              decoded >= old.byteOffset, decoded <= old.fileSize else { return false }
                        return true
                    }
                    return old.source.map { sameSource($0, owner) } == true
                        && positive(old, identity: file.identity, fullSchema: complete,
                                    journalClear: clear, file: file)
                case .unavailable: return false
                }
            }
            switch local.file {
            case .absent:
                // A stale active row with no corresponding file must be
                // reconciled independently; never infer new placement from it.
                guard local.owner == .absent, local.registry == .absent else {
                    result.append(try quarantine(.localConflict)); continue
                }
                result.append(.init(sourcePath: file.path, targetPath: file.path, disposition: .eligibleNewCanonical,
                                    historical: row, inertReceipts: []))
            case let .observed(existing):
                guard stable(existing, matching: file.manifest), localProof(existing),
                      row.confidence != "owner_confirmed_same_band" || abs(row.modifiedUnix - existing.modifiedUnix) <= 0.001 else {
                    result.append(try quarantine(.localConflict)); continue
                }
                result.append(.init(sourcePath: file.path, targetPath: file.path, disposition: .eligibleExistingCanonical,
                                    historical: row, inertReceipts: []))
            case .unavailable:
                result.append(try quarantine(.localEvidenceUnavailable))
            }
        }
        // Detect even a theoretical digest collision/target alias. Phase B
        // must additionally recheck native filesystem ancestry and identity.
        var targets = Set<String>()
        guard result.allSatisfy({ targets.insert($0.targetPath.lowercased()).inserted }) else {
            throw Failure.ambiguousPath
        }
        try rejectParentFileConflicts(targets, cancelled: cancelled)
        if cancelled() { throw CancellationError() }
        return result
    }
}

import Foundation
import CryptoKit

/// Non-activating B2 codec. An intent, creation receipt, or rollback
/// classification is not a filesystem ownership lease or permission to
/// unlink a path. The eventual native writer must supply independently
/// persisted seals, exclusive creation evidence, transaction observation,
/// and freshly pinned destination observations. This module performs no IO.
enum RestoreCaptureOriginRollbackCodec {
    typealias A = RestoreCaptureOriginReadOnlyAdmission
    typealias P = RestoreCaptureOriginPlanner
    enum Failure: Error, Equatable {
        case capacity, malformed, sealMismatch, intentMismatch, provenanceMismatch
        case baselineMismatch, receiptMismatch, observationMismatch
    }
    static let maximumJournalBytes = 32 * 1024 * 1024
    static let maximumOriginBytes = 64 * 1024

    /// expectedIdentity is supplied by the owning operation's independent
    /// durable receipt at readback, not learned from arbitrary bytes.
    /// Computing a seal here never establishes ownership or durability.
    struct SealedBytes: Equatable {
        let bytes: Data
        let expectedIdentity: A.Identity
    }
    struct Node: Codable, Equatable, Hashable {
        let device: UInt64
        let inode: UInt64
        var valid: Bool { inode != 0 }
        init(device: UInt64, inode: UInt64) { self.device = device; self.inode = inode }
        init(_ node: A.Node) { device = node.device; inode = node.inode }
    }
    struct Stamp: Codable, Equatable {
        let node: Node
        let bytes: Int64
        let modifiedSeconds: Int64
        let modifiedNanos: Int64
        let changeSeconds: Int64
        let changeNanos: Int64
        let links: Int64
        var valid: Bool {
            node.valid && bytes >= 0 && links == 1 &&
                (0..<1_000_000_000).contains(modifiedNanos) && (0..<1_000_000_000).contains(changeNanos)
        }
        init(node: Node, bytes: Int64, modifiedSeconds: Int64, modifiedNanos: Int64,
             changeSeconds: Int64, changeNanos: Int64, links: Int64) {
            self.node = node; self.bytes = bytes
            self.modifiedSeconds = modifiedSeconds; self.modifiedNanos = modifiedNanos
            self.changeSeconds = changeSeconds; self.changeNanos = changeNanos; self.links = links
        }
        init(_ stamp: A.Stamp) {
            self.init(node: Node(stamp.node), bytes: stamp.bytes, modifiedSeconds: stamp.modifiedSeconds,
                      modifiedNanos: stamp.modifiedNanos, changeSeconds: stamp.changeSeconds,
                      changeNanos: stamp.changeNanos, links: 1)
        }
    }
    struct FileObservation: Codable, Equatable {
        let path: String
        let root: Node
        let parent: Node
        let identity: A.Identity
        let stamp: Stamp
    }
    enum BaselineKind: String, Codable, Equatable { case absent, existing }
    /// The exact pre-write end parent, already verified by the future
    /// native operation. A missing/uncertain parent must not be invented.
    struct Baseline: Codable, Equatable {
        let path: String
        let root: Node
        let parentPath: String
        let parent: Node
        let kind: BaselineKind
        let existing: FileObservation?
    }

    // The original selected census row remains descriptive. Presence of the
    // predecessor columns separately preserves missing vs SQL NULL.
    private struct Historical: Codable, Equatable {
        let filename: String
        let source: String?
        let confidence: String
        let fileSize: Int64
        let modifiedUnixBits: UInt64
        let byteOffset: Int64
        let status: String
        let lastError: String?
        let retainedBytes: Int64?
        let prefixBytes: Int64?
        let prefixSHA256: String?
        let decodedOffset: Int64?
        let committedOffset: Int64?
        init(_ row: P.PriorRow) {
            filename = row.filename; source = row.source; confidence = row.confidence
            fileSize = row.fileSize; modifiedUnixBits = row.modifiedUnix.bitPattern
            byteOffset = row.byteOffset; status = row.status; lastError = row.lastError
            retainedBytes = row.retainedBytes; prefixBytes = row.prefixBytes; prefixSHA256 = row.prefixSHA256
            decodedOffset = row.decodedOffset; committedOffset = row.committedOffset
        }
        var row: P.PriorRow {
            .init(filename: filename, source: source, confidence: confidence, fileSize: fileSize,
                  modifiedUnix: Double(bitPattern: modifiedUnixBits), byteOffset: byteOffset,
                  status: status, lastError: lastError, retainedBytes: retainedBytes,
                  prefixBytes: prefixBytes, prefixSHA256: prefixSHA256, decodedOffset: decodedOffset,
                  committedOffset: committedOffset)
        }
    }
    private struct PrivateOrigin: Codable, Equatable {
        let version: Int
        let authority: String
        let originID: String
        let fileID: String
        let originalPath: String
        let originalManifestSHA256: String
        let raw: A.Identity
        let capturedUnixBits: UInt64
        let schema: String
        let columns: [String]
        let authorityJournalClear: Bool
        let association: String
        let reason: String
        let historical: Historical?
    }
    struct OriginBinding: Codable, Equatable {
        let originID: String
        let fileID: String
        let privateRecord: A.Identity
    }
    enum Mode: String, Codable, Equatable { case newCopy, preserveExisting }
    struct Entry: Codable, Equatable {
        let entryID: String
        let sourcePath: String
        let targetPath: String
        let identity: A.Identity
        let sourceStamp: Stamp
        let purpose: String
        let baseline: Baseline
        let mode: Mode
        let temporaryPath: String?
        let origins: [OriginBinding]
    }
    struct Intent: Codable, Equatable {
        let version: Int
        let restoreToken: UUID
        let stageID: UUID
        let sourceRoot: Node
        let forbiddenSourceNodes: [Node]
        let destinationRoot: Node
        let manifest: A.Identity
        let history: A.Identity?
        let captureMap: A.Identity
        let entries: [Entry]
    }
    struct PreparedIntent {
        let intent: Intent
        let sealed: SealedBytes
        /// Private-only evidence. Never include these payloads in a diagnostic
        /// or the ordinary mapping journal. A future ledger must persist them
        /// with exact raw completeness and independently verified seals.
        let privateOrigins: [String: SealedBytes]
        fileprivate init(intent: Intent, sealed: SealedBytes, privateOrigins: [String: SealedBytes]) {
            self.intent = intent; self.sealed = sealed; self.privateOrigins = privateOrigins
        }
    }

    /// Captured by the future exclusive creator before writing. It must come
    /// from the original writable descriptor, not a later lookup by name.
    struct Birth: Codable, Equatable {
        let path: String
        let root: Node
        let parent: Node
        let openedEmpty: Stamp
    }
    struct CopyEvidence: Codable, Equatable {
        let entryID: String
        let birth: Birth
        /// Verified full bytes on the original descriptor before close.
        let completed: FileObservation
        /// Only present after an independently observed exclusive publication.
        let published: FileObservation?
    }
    private struct CopyBook: Codable, Equatable {
        let version: Int
        let restoreToken: UUID
        let intent: A.Identity
        let copies: [CopyEvidence]
    }

    enum TransactionObservation: Equatable {
        case verifiedUncommitted(token: UUID, intent: A.Identity)
        case verifiedCommitted(token: UUID, intent: A.Identity)
        case unavailable
    }
    enum Presence: Equatable {
        case absent(path: String, root: Node, parent: Node)
        case file(FileObservation)
        case unavailable
    }
    struct CurrentSlots: Equatable {
        let temporary: Presence
        let target: Presence
    }
    enum RollbackStatus: Equatable {
        case preserveExisting, preserveCommitted, holdTransactionUnknown
        case holdUnreceipted, holdObservationMismatch, alreadyAbsent
        // Review only; not a removal path, permission, or completed rollback.
        case reviewOwnedTemporary, reviewOwnedPublished
    }
    struct Assessment: Equatable {
        let entryID: String
        let status: RollbackStatus
    }

    private static func check(_ cancelled: () -> Bool) throws {
        if cancelled() { throw CancellationError() }
    }
    private static func hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
    private static func identity(_ d: Data) -> A.Identity {
        .init(bytes: Int64(d.count), sha256: hex(d))
    }
    private static func frame(_ domain: String, _ values: [String]) -> String {
        var bytes = Data(domain.utf8)
        bytes.append(0)
        for value in values {
            let part = Data(value.utf8)
            bytes.append(contentsOf: String(part.count).utf8)
            bytes.append(0x3A)
            bytes.append(part)
        }
        return hex(bytes)
    }
    private static func pathParts(_ path: String) throws -> [String] {
        guard path.utf8.count <= 1024 else { throw Failure.malformed }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.count <= 16, parts.first == "captures",
              parts.allSatisfy(P.safeComponent) else { throw Failure.malformed }
        return parts
    }
    private static func parentPath(_ path: String) throws -> String {
        try pathParts(path).dropLast().joined(separator: "/")
    }
    private static func matchingFile(_ observed: FileObservation, path: String,
                                     root: Node, parent: Node, expected: A.Identity) -> Bool {
        observed.path == path && observed.root == root && observed.parent == parent &&
            root.valid && parent.valid && root != parent && parent.device == root.device &&
            observed.identity == expected && expected.valid && observed.stamp.valid &&
            observed.stamp.bytes == expected.bytes && observed.stamp.node.device == root.device &&
            observed.stamp.node != root && observed.stamp.node != parent
    }
    private static func boundedJSON(_ bytes: Data, maximum: Int, cancelled: () -> Bool) throws {
        guard !bytes.isEmpty, bytes.count <= maximum else { throw Failure.capacity }
        var quoted = false, escaped = false, depth = 0, syntax = 0
        for (index, b) in bytes.enumerated() {
            if index % 4096 == 0 { try check(cancelled) }
            if quoted {
                if escaped { escaped = false; continue }
                if b == 0x5C { escaped = true; continue }
                if b == 0x22 { quoted = false; continue }
                guard b >= 0x20 else { throw Failure.malformed }
                continue
            }
            if b == 0x22 { quoted = true; continue }
            if b == 0x7B || b == 0x5B { depth += 1; syntax += 1 }
            else if b == 0x7D || b == 0x5D { depth -= 1; syntax += 1 }
            else if b == 0x2C || b == 0x3A { syntax += 1 }
            guard depth >= 0, depth <= 64, syntax <= 2_000_000 else { throw Failure.capacity }
        }
        guard !quoted, !escaped, depth == 0 else { throw Failure.malformed }
        try check(cancelled)
    }
    private static func seal<T: Encodable>(_ value: T, maximum: Int,
                                           cancelled: () -> Bool) throws -> SealedBytes {
        try check(cancelled)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(value)
        try boundedJSON(bytes, maximum: maximum, cancelled: cancelled)
        let id = identity(bytes)
        try check(cancelled)
        return .init(bytes: bytes, expectedIdentity: id)
    }
    private static func read<T: Codable>(_ type: T.Type, _ value: SealedBytes,
                                         maximum: Int, cancelled: () -> Bool) throws -> T {
        try check(cancelled)
        guard value.expectedIdentity.valid, value.bytes.count <= maximum,
              value.expectedIdentity.bytes == Int64(value.bytes.count),
              identity(value.bytes) == value.expectedIdentity else { throw Failure.sealMismatch }
        try boundedJSON(value.bytes, maximum: maximum, cancelled: cancelled)
        let decoded = try JSONDecoder().decode(T.self, from: value.bytes)
        // Strict bytes, not permissive unknown fields, duplicate keys, older
        // formats, alternate spellings or inferred receipt identities.
        guard try seal(decoded, maximum: maximum, cancelled: cancelled) == value else { throw Failure.sealMismatch }
        return decoded
    }
    private static func provenanceReason(_ reason: P.Reason) throws -> String {
        switch reason {
        case .historicalProofMissing: return "historical-proof-missing"
        case .basenameAlias: return "basename-ambiguous"
        case .localEvidenceUnavailable: return "local-evidence-unavailable"
        case .localConflict: return "local-conflict"
        }
    }
    private static func schemaName(_ schema: P.Schema) -> String {
        switch schema {
        case .absent: return "absent"
        case .predecessor: return "predecessor"
        case .current: return "current"
        }
    }
    private static func validateOrigin(_ origin: PrivateOrigin, receipt: P.InertReceipt) throws {
        guard origin.columns.count <= P.currentColumns.count else { throw Failure.provenanceMismatch }
        let schema = try P.Schema.known(origin.schema == "absent" ? nil : Set(origin.columns))
        guard origin.version == 1, origin.authority == "descriptive-only", origin.schema == schemaName(schema),
              origin.columns == schema.columns.sorted(),
              schema == .current || !origin.authorityJournalClear,
              origin.originID == receipt.originID, origin.fileID == receipt.fileID,
              origin.originalPath == receipt.originalPath, origin.originalManifestSHA256 == receipt.originalManifestSHA256,
              origin.raw.planner == receipt.raw, origin.raw.valid,
              Double(bitPattern: origin.capturedUnixBits).isFinite,
              ["historical-proof-missing", "basename-ambiguous", "local-evidence-unavailable", "local-conflict"].contains(origin.reason),
              origin.association == (origin.reason == "basename-ambiguous" ? "ambiguous-basename" : "descriptive-only"),
              try P.inertReceipt(path: origin.originalPath, identity: origin.raw.planner,
                                 originalManifestSHA256: origin.originalManifestSHA256) == receipt else {
            throw Failure.provenanceMismatch
        }
        if let h = origin.historical {
            let row = h.row
            guard schema != .absent, row.modifiedUnix.isFinite,
                  try P.replayVisibleBasename(origin.originalPath) == row.filename,
                  (row.retainedBytes != nil) == schema.columns.contains("retained_bytes"),
                  (row.prefixBytes != nil) == schema.columns.contains("prefix_bytes"),
                  (row.decodedOffset != nil) == schema.columns.contains("decoded_offset"),
                  (row.committedOffset != nil) == schema.columns.contains("committed_offset"),
                  schema.columns.contains("prefix_sha256") || row.prefixSHA256 == nil else { throw Failure.provenanceMismatch }
            var budget = P.InputBudget()
            try budget.row(row)
        }
    }
    // Swift String equality is canonically equivalent, not byte identity.
    // Preserve original selected metadata exactly, including the timestamp
    // bit pattern and nil/empty/descriptive distinctions.
    private static func exactHistorical(_ lhs: P.PriorRow?, _ rhs: P.PriorRow?) -> Bool {
        func text(_ a: String?, _ b: String?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return x.utf8.elementsEqual(y.utf8)
            default: return false
            }
        }
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (a?, b?):
            return text(a.filename, b.filename) && text(a.source, b.source) &&
                text(a.confidence, b.confidence) && a.fileSize == b.fileSize &&
                a.modifiedUnix.bitPattern == b.modifiedUnix.bitPattern && a.byteOffset == b.byteOffset &&
                text(a.status, b.status) && text(a.lastError, b.lastError) &&
                a.retainedBytes == b.retainedBytes && a.prefixBytes == b.prefixBytes &&
                text(a.prefixSHA256, b.prefixSHA256) && a.decodedOffset == b.decodedOffset &&
                a.committedOffset == b.committedOffset
        default: return false
        }
    }
    private static func newOrigin(_ item: P.Proposed, advisory: A.Advisory, historical: P.PriorRow?,
                                  receipt: P.InertReceipt, reason: P.Reason,
                                  cancelled: () -> Bool) throws -> SealedBytes {
        guard exactHistorical(historical, item.historical) else { throw Failure.provenanceMismatch }
        let reasonName = try provenanceReason(reason)
        let raw = A.Identity(bytes: receipt.raw.bytes, sha256: receipt.raw.sha256)
        let origin = PrivateOrigin(version: 1, authority: "descriptive-only", originID: receipt.originID,
            fileID: receipt.fileID, originalPath: receipt.originalPath,
            originalManifestSHA256: receipt.originalManifestSHA256, raw: raw,
            capturedUnixBits: advisory.capturedAt.timeIntervalSince1970.bitPattern,
            schema: schemaName(advisory.census.schema), columns: advisory.census.schema.columns.sorted(),
            authorityJournalClear: advisory.census.authorityJournalClear,
            association: reasonName == "basename-ambiguous" ? "ambiguous-basename" : "descriptive-only",
            reason: reasonName, historical: historical.map(Historical.init))
        try validateOrigin(origin, receipt: receipt)
        return try seal(origin, maximum: maximumOriginBytes, cancelled: cancelled)
    }

    static func prepareIntent(advisory: A.Advisory, restoreToken: UUID, destinationRoot: Node,
                              baselines: [String: Baseline], retainedPrivateOrigins: [String: SealedBytes],
                              cancelled: () -> Bool = { false }) throws -> PreparedIntent {
        try check(cancelled)
        let sourceRoot = Node(advisory.expectation.root)
        guard sourceRoot.valid else { throw Failure.intentMismatch }
        guard destinationRoot.valid, destinationRoot != sourceRoot,
              baselines.count <= P.maxFiles, retainedPrivateOrigins.count <= P.maxFiles,
              advisory.census.rows.count <= P.maxFiles else { throw Failure.capacity }
        let schema = advisory.census.schema
        guard try P.Schema.known(schema == .absent ? nil : schema.columns) == schema,
              schema != .absent || advisory.census.rows.isEmpty,
              schema == .current || !advisory.census.authorityJournalClear else { throw Failure.provenanceMismatch }
        let map = try A.versionTwoMappingBytes(for: advisory, restoreToken: restoreToken, cancelled: cancelled)
        let mapID = identity(map)
        // A destination receipt can never authorize cleanup of an inode
        // observed in the private source stage, including its root/markers.
        var sourceNodes: Set<Node> = [sourceRoot]
        for stamp in advisory.sourceStamps.values {
            try check(cancelled)
            let source = Stamp(stamp)
            guard source.valid, source.node.device == sourceRoot.device,
                  sourceNodes.insert(source.node).inserted else { throw Failure.intentMismatch }
        }
        guard !sourceNodes.contains(destinationRoot) else { throw Failure.baselineMismatch }
        let forbiddenSourceNodes = sourceNodes.sorted {
            $0.device == $1.device ? $0.inode < $1.inode : $0.device < $1.device
        }
        var historicalByName = [String: P.PriorRow]()
        var rowBudget = P.InputBudget()
        for row in advisory.census.rows {
            try check(cancelled); try rowBudget.row(row)
            guard historicalByName.updateValue(row, forKey: row.filename) == nil else { throw Failure.provenanceMismatch }
        }
        var entries = [Entry](), parents = [String: Node](), reverseParents = [Node: String]()
        var existingNodes = Set<Node>()
        var origins = [String: SealedBytes](), usedRetained = Set<String>()
        var privateBytes = 0, estimated = 4096 + forbiddenSourceNodes.count * 128
        guard estimated <= maximumJournalBytes else { throw Failure.capacity }
        for item in advisory.proposed.sorted(by: { $0.sourcePath < $1.sourcePath }) {
            try check(cancelled)
            guard let raw = advisory.captureRecords[item.sourcePath], let sourceStamp = advisory.sourceStamps[item.sourcePath],
                  let baseline = baselines[item.targetPath], baseline.path == item.targetPath,
                  baseline.root == destinationRoot, baseline.parent.valid, baseline.parent != destinationRoot,
                  baseline.parent.device == destinationRoot.device, !sourceNodes.contains(baseline.parent),
                  try parentPath(item.targetPath) == baseline.parentPath else { throw Failure.baselineMismatch }
            if let old = parents[baseline.parentPath] {
                guard old == baseline.parent else { throw Failure.baselineMismatch }
            }
            if let old = reverseParents[baseline.parent] {
                guard old == baseline.parentPath else { throw Failure.baselineMismatch }
            }
            parents[baseline.parentPath] = baseline.parent
            reverseParents[baseline.parent] = baseline.parentPath

            let mode: Mode
            let source = Stamp(sourceStamp)
            guard source.valid, source.bytes == raw.bytes,
                  source.node.device == advisory.expectation.root.device else { throw Failure.intentMismatch }
            switch baseline.kind {
            case .absent:
                guard baseline.existing == nil, item.disposition != .eligibleExistingCanonical else { throw Failure.baselineMismatch }
                mode = .newCopy
            case .existing:
                guard let existing = baseline.existing, item.disposition != .eligibleNewCanonical,
                      matchingFile(existing, path: item.targetPath, root: destinationRoot,
                                   parent: baseline.parent, expected: raw),
                      !sourceNodes.contains(existing.stamp.node),
                      existingNodes.insert(existing.stamp.node).inserted else { throw Failure.baselineMismatch }
                mode = .preserveExisting
            }
            let purpose: String
            switch item.disposition {
            case .eligibleNewCanonical: purpose = "canonical-new-candidate"
            case .eligibleExistingCanonical: purpose = "canonical-existing-untouched"
            case .unrelated: purpose = "unrelated-capture"
            case .quarantine: purpose = "quarantine-candidate"
            case .retainInert: purpose = "inert-retained"
            }
            let id = frame("strap.restore.origin.entry.v3", [mapID.sha256, item.sourcePath, item.targetPath,
                                                            String(raw.bytes), raw.sha256])
            let temporary: String?
            if mode == .newCopy {
                let slot = frame("strap.restore.origin.temp.v3", [restoreToken.uuidString, id])
                let candidate = baseline.parentPath + "/.strap-restore-origin-v3-" + slot + ".partial"
                _ = try pathParts(candidate)
                temporary = candidate
            } else { temporary = nil }

            var bindings = [OriginBinding]()
            for receipt in item.inertReceipts {
                try check(cancelled)
                let privateRecord: SealedBytes
                switch item.disposition {
                case let .quarantine(reason):
                    let name = (item.sourcePath as NSString).lastPathComponent
                    privateRecord = try newOrigin(item, advisory: advisory, historical: historicalByName[name],
                                                  receipt: receipt, reason: reason, cancelled: cancelled)
                case .retainInert:
                    guard let retained = retainedPrivateOrigins[receipt.originID], usedRetained.insert(receipt.originID).inserted else {
                        throw Failure.provenanceMismatch
                    }
                    let decoded = try read(PrivateOrigin.self, retained, maximum: maximumOriginBytes, cancelled: cancelled)
                    try validateOrigin(decoded, receipt: receipt)
                    privateRecord = retained
                default: throw Failure.provenanceMismatch
                }
                guard origins.count < P.maxFiles, origins[receipt.originID] == nil,
                      privateRecord.bytes.count <= maximumJournalBytes - privateBytes else { throw Failure.capacity }
                privateBytes += privateRecord.bytes.count
                origins[receipt.originID] = privateRecord
                bindings.append(.init(originID: receipt.originID, fileID: receipt.fileID,
                                      privateRecord: privateRecord.expectedIdentity))
            }
            let sourceAndTargetBytes: Int = item.sourcePath.utf8.count + item.targetPath.utf8.count
            let temporaryBytes: Int = temporary?.utf8.count ?? 0
            let sourceTargetAndTemporaryBytes: Int = sourceAndTargetBytes + temporaryBytes
            let allPathBytes: Int = sourceTargetAndTemporaryBytes + baseline.parentPath.utf8.count
            let estimatedPathBytes: Int = 2 * allPathBytes
            let estimatedBindingBytes: Int = bindings.count * 350
            let addition: Int = 2048 + estimatedPathBytes + estimatedBindingBytes
            guard addition <= maximumJournalBytes - estimated else { throw Failure.capacity }
            estimated += addition
            entries.append(.init(entryID: id, sourcePath: item.sourcePath, targetPath: item.targetPath,
                identity: raw, sourceStamp: source, purpose: purpose, baseline: baseline,
                mode: mode, temporaryPath: temporary, origins: bindings.sorted { $0.originID < $1.originID }))
        }
        // A regular existing file cannot also identify any entry's end
        // parent directory, even across two different destination paths.
        guard existingNodes.isDisjoint(with: Set(reverseParents.keys)) else { throw Failure.baselineMismatch }
        guard Set(entries.map(\.targetPath)) == Set(baselines.keys),
              usedRetained == Set(retainedPrivateOrigins.keys),
              Set(entries.map(\.entryID)).count == entries.count else { throw Failure.intentMismatch }
        // A deterministic temp cannot identify another destination file
        // or be its ancestor. Source and destination roots are distinct.
        // No guessed sibling/path cleanup is authorized.
        var outputPaths = Set(entries.map { $0.targetPath.lowercased() })
        for entry in entries {
            if let temporary = entry.temporaryPath {
                guard outputPaths.insert(temporary.lowercased()).inserted else { throw Failure.intentMismatch }
            }
        }
        try P.rejectParentFileConflicts(outputPaths, cancelled: cancelled)
        let e = advisory.expectation
        let value = Intent(version: 3, restoreToken: restoreToken, stageID: e.stageID,
            sourceRoot: sourceRoot, forbiddenSourceNodes: forbiddenSourceNodes, destinationRoot: destinationRoot,
            manifest: e.manifest, history: e.history, captureMap: mapID, entries: entries)
        return .init(intent: value, sealed: try seal(value, maximum: maximumJournalBytes, cancelled: cancelled),
                     privateOrigins: origins)
    }

    /// Re-derive from the exact fresh B1 proposal and the *original* sealed
    /// baseline, not from present-day absence after a crash. The expected
    /// intent seal must have been independently persisted before writes.
    static func validateIntent(_ sealed: SealedBytes, against advisory: A.Advisory,
                               restoreToken: UUID, destinationRoot: Node,
                               retainedPrivateOrigins: [String: SealedBytes],
                               cancelled: () -> Bool = { false }) throws -> PreparedIntent {
        let decoded = try read(Intent.self, sealed, maximum: maximumJournalBytes, cancelled: cancelled)
        guard decoded.version == 3, decoded.restoreToken == restoreToken,
              decoded.destinationRoot == destinationRoot, decoded.entries.count <= P.maxFiles else { throw Failure.intentMismatch }
        var baseline = [String: Baseline]()
        for entry in decoded.entries {
            try check(cancelled)
            guard baseline.updateValue(entry.baseline, forKey: entry.targetPath) == nil else { throw Failure.intentMismatch }
        }
        let rebuilt = try prepareIntent(advisory: advisory, restoreToken: restoreToken, destinationRoot: destinationRoot,
            baselines: baseline, retainedPrivateOrigins: retainedPrivateOrigins, cancelled: cancelled)
        guard rebuilt.sealed == sealed else { throw Failure.intentMismatch }
        return rebuilt
    }

    private static func entries(_ prepared: PreparedIntent, cancelled: () -> Bool) throws -> [String: Entry] {
        guard prepared.intent.version == 3, prepared.intent.entries.count <= P.maxFiles,
              try seal(prepared.intent, maximum: maximumJournalBytes, cancelled: cancelled) == prepared.sealed else {
            throw Failure.intentMismatch
        }
        var result = [String: Entry]()
        for entry in prepared.intent.entries {
            try check(cancelled)
            guard result.updateValue(entry, forKey: entry.entryID) == nil else { throw Failure.intentMismatch }
        }
        return result
    }

    static func sealCopyBook(_ copies: [CopyEvidence], intent prepared: PreparedIntent,
                             cancelled: () -> Bool = { false }) throws -> SealedBytes {
        let index = try entries(prepared, cancelled: cancelled)
        guard copies.count <= index.count else { throw Failure.capacity }
        var seen = Set<String>(), nodes = Set<Node>()
        let preservedNodes = Set(prepared.intent.entries.compactMap { $0.baseline.existing?.stamp.node })
        let forbiddenNodes = Set(prepared.intent.forbiddenSourceNodes)
        let destinationParentNodes = Set(prepared.intent.entries.map { $0.baseline.parent })
        var estimated = 4096
        for evidence in copies {
            try check(cancelled)
            guard let entry = index[evidence.entryID], entry.mode == .newCopy,
                  entry.baseline.kind == .absent, let temporary = entry.temporaryPath,
                  seen.insert(evidence.entryID).inserted else { throw Failure.receiptMismatch }
            let b = evidence.birth, baseline = entry.baseline, root = prepared.intent.destinationRoot
            guard b.path == temporary, b.root == root, b.parent == baseline.parent,
                  b.openedEmpty.valid, b.openedEmpty.bytes == 0, b.openedEmpty.node.device == root.device,
                  b.openedEmpty.node != root, b.openedEmpty.node != baseline.parent,
                  !preservedNodes.contains(b.openedEmpty.node), !forbiddenNodes.contains(b.openedEmpty.node),
                  !destinationParentNodes.contains(b.openedEmpty.node),
                  nodes.insert(b.openedEmpty.node).inserted,
                  matchingFile(evidence.completed, path: temporary, root: root, parent: baseline.parent, expected: entry.identity),
                  evidence.completed.stamp.node == b.openedEmpty.node else { throw Failure.receiptMismatch }
            if let published = evidence.published {
                guard matchingFile(published, path: entry.targetPath, root: root, parent: baseline.parent, expected: entry.identity),
                      published.stamp.node == b.openedEmpty.node,
                      published.stamp.modifiedSeconds == evidence.completed.stamp.modifiedSeconds,
                      published.stamp.modifiedNanos == evidence.completed.stamp.modifiedNanos else { throw Failure.receiptMismatch }
            }
            let addition = 4096 + 4 * (temporary.utf8.count + entry.targetPath.utf8.count)
            guard addition <= maximumJournalBytes - estimated else { throw Failure.capacity }
            estimated += addition
        }
        let book = CopyBook(version: 3, restoreToken: prepared.intent.restoreToken, intent: prepared.sealed.expectedIdentity,
                            copies: copies.sorted { $0.entryID < $1.entryID })
        return try seal(book, maximum: maximumJournalBytes, cancelled: cancelled)
    }
    private static func validatedCopies(_ sealed: SealedBytes?, intent: PreparedIntent,
                                        cancelled: () -> Bool) throws -> [String: CopyEvidence] {
        guard let sealed else { return [:] }
        let decoded = try read(CopyBook.self, sealed, maximum: maximumJournalBytes, cancelled: cancelled)
        guard decoded.version == 3, decoded.restoreToken == intent.intent.restoreToken,
              decoded.intent == intent.sealed.expectedIdentity,
              try sealCopyBook(decoded.copies, intent: intent, cancelled: cancelled) == sealed else { throw Failure.receiptMismatch }
        return Dictionary(uniqueKeysWithValues: decoded.copies.map { ($0.entryID, $0) })
    }

    /// Independent observations only. Neither an inferred name, an old stamp,
    /// byte equality alone, an unrecorded rename, nor marker absence can
    /// authorize cleanup. The return contains entry IDs/statuses, no paths.
    static func assessRollback(intent prepared: PreparedIntent, copyBook: SealedBytes?,
                               transaction: TransactionObservation, current: [String: CurrentSlots],
                               cancelled: () -> Bool = { false }) throws -> [Assessment] {
        let index = try entries(prepared, cancelled: cancelled)
        guard current.count <= index.count, current.keys.allSatisfy({ index[$0] != nil }) else {
            throw Failure.observationMismatch
        }
        let copies = try validatedCopies(copyBook, intent: prepared, cancelled: cancelled)
        let id = prepared.sealed.expectedIdentity, token = prepared.intent.restoreToken
        let uncommitted = transaction == .verifiedUncommitted(token: token, intent: id)
        let committed = transaction == .verifiedCommitted(token: token, intent: id)
        var result = [Assessment]()
        for entry in prepared.intent.entries {
            try check(cancelled)
            let status: RollbackStatus
            if committed { status = .preserveCommitted }
            else if entry.mode == .preserveExisting { status = .preserveExisting }
            else if !uncommitted { status = .holdTransactionUnknown }
            else if let copy = copies[entry.entryID], let now = current[entry.entryID], let temporary = entry.temporaryPath {
                let root = prepared.intent.destinationRoot, parent = entry.baseline.parent
                let missingTemp = now.temporary == .absent(path: temporary, root: root, parent: parent)
                let missingTarget = now.target == .absent(path: entry.targetPath, root: root, parent: parent)
                if missingTemp && missingTarget { status = .alreadyAbsent }
                else if let published = copy.published, missingTemp, now.target == .file(published) {
                    status = .reviewOwnedPublished
                } else if copy.published == nil, missingTarget, now.temporary == .file(copy.completed) {
                    status = .reviewOwnedTemporary
                } else { status = .holdObservationMismatch }
            } else if copies[entry.entryID] == nil { status = .holdUnreceipted }
            else { status = .holdObservationMismatch }
            result.append(.init(entryID: entry.entryID, status: status))
        }
        try check(cancelled)
        return result
    }
}

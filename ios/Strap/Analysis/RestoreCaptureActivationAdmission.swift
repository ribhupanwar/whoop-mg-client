import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Negative-only pre-activation interlock. No quarantine or ownership repair:
/// only a private, previously verified full historical source can proceed to
/// the existing same-path restore. Any uncertain active raw must stay in its
/// original staged archive. This receipt is local staging data, not an export.
enum RestoreCaptureActivationAdmission {
    typealias A = RestoreCaptureOriginReadOnlyAdmission
    typealias P = RestoreCaptureOriginPlanner
    static let receiptName = "restore-capture-admission-v1.json"
    enum Failure: Error { case unproven, changed, capacity }
    struct Proof: Codable, Equatable {
        let version: Int
        let stageID: UUID
        let root: A.Node
        let manifest: A.Identity
        let history: A.Identity
        let stamps: [String: A.Stamp]
        let active: [String: A.Identity]
        let rows: [P.PriorRow]
    }

    /// Only this checked source/local observation may start same-path
    /// active copies in the uninterrupted startup transaction.
    struct Admission {
        let owners: [String: Bool]
        fileprivate let sourceRoot: A.Node
        fileprivate let sourceStamps: [String: A.Stamp]
        fileprivate let active: [String: A.Identity]
        fileprivate let existing: [String: A.Stamp]
    }

    private static func folded(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.lowercased()
    }
    private static func exact(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }
    private static func exactOptional(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return exact(x, y)
        default: return false
        }
    }
    private static func sameRegistry(_ a: [String: String], _ b: [String: String]) -> Bool {
        a.count == b.count && a.allSatisfy { key, value in
            b[key].map { exact(value, $0) } ?? false
        }
    }
    private static func identity(_ record: PersistenceDiagnostics.FileRecord) -> A.Identity {
        .init(bytes: Int64(record.bytes), sha256: record.sha256)
    }
    private static func encoded(_ proof: Proof) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(proof)
        guard !bytes.isEmpty, bytes.count <= A.maximumJournalBytes else { throw Failure.capacity }
        return bytes
    }
    private static func check(_ cancelled: () -> Bool) throws {
        if cancelled() { throw CancellationError() }
    }

    /// Only the existing four replay/owner lookup layouts. Unrelated nested
    /// and non-replay capture files do not become active ownership claims.
    static func activeRecords(_ manifest: PersistenceDiagnostics.Manifest) throws -> [String: A.Identity] {
        guard manifest.files.count <= P.maxFiles else { throw Failure.capacity }
        let layouts = [["captures"], ["captures", "passive-live"], ["captures", "aptures"],
                       ["captures", "aptures", "passive-live"]]
        var active = [String: A.Identity](), names = Set<String>()
        var textBytes = 0
        for record in manifest.files where record.path.hasPrefix("captures/") {
            let parts = record.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard let name = parts.last,
                  ["jsonl", "strapcap"].contains((name as NSString).pathExtension.lowercased()),
                  layouts.contains(parts.dropLast().map(folded)) else { continue }
            guard try P.replayVisibleBasename(record.path) == name,
                  HistoryDatabase.isValidCaptureFilename(name),
                  names.insert(folded(name)).inserted,
                  record.path.utf8.count <= P.maxTextBytes - textBytes else { throw Failure.unproven }
            textBytes += record.path.utf8.count
            let value = identity(record)
            guard value.valid, value.bytes > 0, active.updateValue(value, forKey: record.path) == nil else {
                throw Failure.unproven
            }
        }
        return active
    }

    /// Called only by the owner of the copied and structurally verified
    /// private stage, in the preparation worker. No current local admission
    /// is claimed here: missing locals deliberately leave every qualified
    /// historical raw in localEvidenceUnavailable.
    static func prepareProof(root: URL, expected: A.ExpectedStage,
                             manifest: PersistenceDiagnostics.Manifest,
                             cancelled: @escaping () -> Bool) throws -> Data? {
        try check(cancelled)
        let active = try activeRecords(manifest)
        guard !active.isEmpty else { return nil }
        guard let history = expected.history else { throw Failure.unproven }
        let proposal = try A.provePrivateStage(root: root, expected: expected,
            locals: [:], existingInert: [:], cancelled: cancelled)
        guard proposal.census.schema == .current, proposal.census.authorityJournalClear else { throw Failure.unproven }
        var rows = [P.PriorRow](), seen = Set<String>()
        for item in proposal.proposed where active[item.sourcePath] != nil {
            try check(cancelled)
            guard case .quarantine(.localEvidenceUnavailable) = item.disposition,
                  let row = item.historical,
                  proposal.captureRecords[item.sourcePath] == active[item.sourcePath],
                  seen.insert(item.sourcePath).inserted else { throw Failure.unproven }
            rows.append(row)
        }
        guard seen == Set(active.keys), rows.count == active.count else { throw Failure.unproven }
        let proof = Proof(version: 1, stageID: expected.stageID, root: expected.root,
            manifest: expected.manifest, history: history, stamps: proposal.sourceStamps,
            active: active, rows: rows.sorted { $0.filename < $1.filename })
        try check(cancelled)
        return try encoded(proof)
    }

    private static func readProof(_ root: URL, active: [String: A.Identity],
                                  preview: StrapBackup.Preview, stageID: UUID) throws -> Proof {
        let rootNode = try A.observeRoot(root)
        let bytes = try A.readOwnedSmallRecord(root: root, expectedRoot: rootNode, path: receiptName,
                                               maximum: A.maximumJournalBytes)
        let proof = try JSONDecoder().decode(Proof.self, from: bytes)
        guard try encoded(proof) == bytes, proof.version == 1, proof.stageID == stageID,
              proof.root == rootNode, proof.manifest.valid,
              proof.manifest.sha256 == preview.manifestSHA256,
              proof.active == active, proof.rows.count == active.count,
              proof.stamps.count <= P.maxFiles + 4 else { throw Failure.changed }
        let histories = preview.manifest.files.filter { $0.path == "history.sqlite" }
        guard histories.count == 1, let history = histories.first, identity(history) == proof.history else {
            throw Failure.changed
        }
        let captures = preview.manifest.files.filter { $0.path.hasPrefix("captures/") }
        let required = Set(captures.map { $0.path }).union(["manifest.json", "history.sqlite",
            "restore-stage.json", "restore-preflight.json"])
        guard Set(proof.stamps.keys) == required,
              proof.stamps["manifest.json"]?.bytes == proof.manifest.bytes,
              proof.stamps["history.sqlite"]?.bytes == proof.history.bytes else { throw Failure.changed }
        for (path, value) in active where proof.stamps[path]?.bytes != value.bytes { throw Failure.changed }
        try A.requireOwnedStageStamps(root: root, expectedRoot: rootNode, stamps: proof.stamps)
        return proof
    }

    /// Pinned-root observations of the existing private destination. Do not
    /// create directories, ignore enumeration errors, follow a leaf symlink,
    /// or infer absence from an unverified path.
    private static func children(_ directory: URL) throws -> [URL] {
        let node = try A.observeRoot(directory)
        let values = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.count <= P.maxFiles, try A.observeRoot(directory) == node else { throw Failure.changed }
        return values
    }
    private static func childDirectory(_ parent: URL, name: String) throws -> URL? {
        let aliases = try children(parent).filter { folded($0.lastPathComponent) == folded(name) }
        guard aliases.count <= 1 else { throw Failure.unproven }
        guard let url = aliases.first else { return nil }
        guard exact(url.lastPathComponent, name) else { throw Failure.unproven }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.unproven }
        _ = try A.observeRoot(url)
        return url
    }

    private static func localPaths(documents: URL, wanted: Set<String>) throws -> [String: [String]] {
        // A new container's Documents directory may not yet exist. Prove
        // exact absence from its actual parent, rather than treating failure
        // to enumerate the root as absence.
        guard let actual = try childDirectory(documents.deletingLastPathComponent(),
                                             name: documents.lastPathComponent) else { return [:] }
        guard let captures = try childDirectory(actual, name: "captures") else { return [:] }
        var locations: [(URL, String)] = [(captures, "captures")]
        if let passive = try childDirectory(captures, name: "passive-live") {
            locations.append((passive, "captures/passive-live"))
        }
        if let old = try childDirectory(captures, name: "aptures") {
            locations.append((old, "captures/aptures"))
            if let passive = try childDirectory(old, name: "passive-live") {
                locations.append((passive, "captures/aptures/passive-live"))
            }
        }
        var result = [String: [String]](), count = 0
        for (directory, prefix) in locations {
            for url in try children(directory) {
                guard wanted.contains(folded(url.lastPathComponent)) else { continue }
                count += 1
                guard count <= P.maxFiles else { throw Failure.capacity }
                result[folded(url.lastPathComponent), default: []].append(prefix + "/" + url.lastPathComponent)
            }
        }
        return result
    }

    /// Local history is read via its ordinary read-only WAL connection, not
    /// by opening an extra file descriptor on a live SQLite main file.
    /// The app startup owner has not created BandLink/history writers yet.
    private static func localCensus(_ support: URL) throws -> P.Census {
        let name = "strap-history-v18.sqlite"
        let node = try A.observeRoot(support)
        let names = Set([name, name + "-wal", name + "-shm", name + "-journal"])
        var observed = [String: URL]()
        for url in try children(support) {
            let leaf = url.lastPathComponent
            guard names.contains(folded(leaf)) else { continue }
            var status = stat()
            guard names.contains(leaf), observed.updateValue(url, forKey: leaf) == nil,
                  lstat(url.path, &status) == 0, (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  status.st_nlink == 1, UInt64(truncatingIfNeeded: status.st_dev) == node.device else {
                throw Failure.unproven
            }
        }
        guard let database = observed[name] else {
            guard observed.isEmpty else { throw Failure.unproven }
            return .init(schema: .absent, authorityJournalClear: false, rows: [])
        }
        // An extant rollback journal isn't a positively settled local owner
        // census. The ordinary read-only WAL reader may read existing sidecars,
        // but no extra SQLite-main descriptor is opened or closed here.
        guard observed[name + "-journal"] == nil else { throw Failure.unproven }
        let reader = try HistoryDatabase(url: database, readOnly: true)
        let census = try reader.readLocalRestoreCaptureOriginCensus()
        guard try A.observeRoot(support) == node else { throw Failure.changed }
        return census
    }

    /// A new activation can proceed only for an exact positive original
    /// capture inventory and an independently observed compatible local slot.
    /// No previous or unowned local file is promoted. No receipt is returned
    /// for unknown ownership; the entire staged request is held unchanged.
    static func admit(preview: StrapBackup.Preview, stageID: UUID,
                      support: URL, documents: URL, defaults: UserDefaults) throws -> Admission {
        let active = try activeRecords(preview.manifest)
        guard !active.isEmpty else { throw Failure.unproven }
        let proof = try readProof(preview.folder, active: active, preview: preview, stageID: stageID)
        // Re-read the bounded typed rows from the same verified private
        // SQLite source. A locally altered/unknown staging marker cannot
        // substitute for the original full-prefix authority. The expensive
        // structural check already completed in the preparation worker.
        let originalCensus = try HistoryDatabase.readAdmittedPrivateStageCaptureCensus(
            preview.folder.appendingPathComponent("history.sqlite"))
        guard originalCensus.schema == .current, originalCensus.authorityJournalClear else { throw Failure.unproven }
        try A.requireOwnedStageStamps(root: preview.folder, expectedRoot: proof.root, stamps: proof.stamps)
        let localCensus = try localCensus(support)
        let registry = try CaptureSourceRegistry.checkedRestoreMapping(defaults: defaults)
        let names = Set(proof.rows.map { folded($0.filename) })
        guard names.count == active.count else { throw Failure.unproven }
        let existing = try localPaths(documents: documents, wanted: names)
        var localRows = [String: [P.PriorRow]](), sourceRows = [String: P.PriorRow]()
        for row in localCensus.rows where names.contains(folded(row.filename)) {
            localRows[folded(row.filename), default: []].append(row)
        }
        for row in originalCensus.rows where names.contains(folded(row.filename)) {
            guard sourceRows.updateValue(row, forKey: folded(row.filename)) == nil else { throw Failure.unproven }
        }
        for row in proof.rows {
            guard let actual = sourceRows[folded(row.filename)], actual == row,
                  exact(actual.filename, row.filename),
                  exactOptional(actual.source, row.source) else {
                throw Failure.changed
            }
        }
        var registryByName = [String: (String, String)]()
        for (name, source) in registry {
            guard registryByName.updateValue((name, source), forKey: folded(name)) == nil else { throw Failure.unproven }
        }
        var locals = [String: P.Local](), inputs = [P.InputFile]()
        var existingStamps = [String: A.Stamp]()
        for path in active.keys.sorted() {
            guard let value = active[path], let stamp = proof.stamps[path],
                  let name = try P.replayVisibleBasename(path),
                  let historical = sourceRows[folded(name)], exact(historical.filename, name) else { throw Failure.changed }
            let candidates = existing[folded(name)] ?? []
            let owners = localRows[folded(name)] ?? []
            guard candidates.count <= 1, owners.count <= 1,
                  owners.first.map({ exact($0.filename, name) }) ?? true else { throw Failure.unproven }
            let owner: P.LocalOwner
            if let old = owners.first {
                owner = .observed(old, completeSchema: localCensus.schema == .current,
                                  authorityJournalClear: localCensus.authorityJournalClear)
            } else {
                guard localCensus.schema == .absent || localCensus.authorityJournalClear else { throw Failure.unproven }
                owner = .absent
            }
            let observedRegistry: P.Registry
            if let registered = registryByName[folded(name)] {
                guard exact(registered.0, name) else { throw Failure.unproven }
                observedRegistry = .present(registered.1)
            } else { observedRegistry = .absent }
            let file: P.LocalFile
            if let candidate = candidates.first {
                // A local unowned/orphan file is not a new source claim.
                guard exact(candidate, path), let old = owners.first,
                      let oldSource = old.source, let source = historical.source,
                      exact(oldSource, source) else { throw Failure.unproven }
                let (observed, stamp) = try A.observeExactLocalCaptureStamp(documents: documents, path: path, expected: value)
                existingStamps[path] = stamp
                file = .observed(observed)
            } else { file = .absent }
            locals[path] = .init(file: file, owner: owner, registry: observedRegistry, aliases: .clear)
            inputs.append(.init(path: path, manifest: value.planner, verifiedPrivateCopy:
                .init(identity: value.planner, modifiedUnix: stamp.modifiedUnix, closed: true)))
        }
        let plan = try P.plan(files: inputs,
            census: originalCensus,
            locals: locals, existingInert: [:], manifestSHA256: preview.manifestSHA256)
        var permitted = [String: Bool]()
        for item in plan {
            guard item.targetPath == item.sourcePath,
                  item.disposition == .eligibleNewCanonical || item.disposition == .eligibleExistingCanonical,
                  let name = try P.replayVisibleBasename(item.sourcePath),
                  permitted.updateValue(item.disposition == .eligibleExistingCanonical, forKey: name) == nil else { throw Failure.unproven }
        }
        guard permitted.count == active.count,
              try sameRegistry(registry, CaptureSourceRegistry.checkedRestoreMapping(defaults: defaults)) else {
            throw Failure.changed
        }
        // Before returning to the same startup transaction, recheck the
        // private stage's exact previously held inode/time identities.
        try A.requireOwnedStageStamps(root: preview.folder, expectedRoot: proof.root, stamps: proof.stamps)
        return .init(owners: permitted, sourceRoot: proof.root, sourceStamps: proof.stamps,
                     active: active, existing: existingStamps)
    }

    /// No callback or cleanup of an uncertain output. Keep the source's
    /// originally verified stamp and actual writable creator through the
    /// entire exclusive same-path publication.
    static func copyNew(_ admission: Admission, source: URL, documents: URL, path: String,
                        temporaryLeaf: String) throws -> A.ActivePublication {
        guard let name = try P.replayVisibleBasename(path), admission.owners[name] == false,
              let identity = admission.active[path], let stamp = admission.sourceStamps[path] else {
            throw Failure.unproven
        }
        let copy = try A.ActiveRestoreCopy(source: source, expectedRoot: admission.sourceRoot,
            path: path, sourceStamp: stamp, expected: identity, documents: documents, temporaryLeaf: temporaryLeaf)
        try copy.complete()
        return try copy.publish()
    }

    static func writeJournal(_ admission: Admission, source: URL, bytes: Data) throws -> A.ActiveJournalObservation {
        try A.requireOwnedStageStamps(root: source, expectedRoot: admission.sourceRoot, stamps: admission.sourceStamps)
        return try A.writeActiveJournal(root: source, expectedRoot: admission.sourceRoot, bytes: bytes)
    }

    /// Final same-creator and previous local-file checks immediately before
    /// SQLite commit. No deletion authority follows from these observations.
    static func verifyBeforeCommit(_ admission: Admission, source: URL, documents: URL,
                                   published: [String: A.ActivePublication]) throws {
        let expectedNew = Set(admission.active.keys).subtracting(admission.existing.keys)
        guard Set(published.keys) == expectedNew else { throw Failure.changed }
        try A.requireOwnedStageStamps(root: source, expectedRoot: admission.sourceRoot, stamps: admission.sourceStamps)
        for (path, stamp) in admission.existing {
            guard let identity = admission.active[path],
                  try A.observeExactLocalCaptureStamp(documents: documents, path: path, expected: identity).1 == stamp else {
                throw Failure.changed
            }
        }
        for (path, actual) in published {
            guard actual.path == path, actual.identity == admission.active[path] else { throw Failure.changed }
            try A.verifyActivePublication(documents: documents, publication: actual)
        }
    }
}

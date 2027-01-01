import XCTest
import CryptoKit
import Darwin
@testable import Strap

/// Disposable native integration seam only. This is NOT an activation
/// implementation or permission to restore/delete a person's records.
/// It exercises the actual backup producer, staging, read-only proof,
/// descriptor copy, sealed receipt codec, SQLite raw merge and replay.
final class RestoreCaptureOriginQuarantineIntegrationTests: XCTestCase {
    private typealias A = RestoreCaptureOriginReadOnlyAdmission
    private typealias P = RestoreCaptureOriginPlanner
    private typealias R = RestoreCaptureOriginRollbackCodec
    private enum TrialFailure: Error { case invalid, conflict, intentionalRollback }
    private let owner = "SYNTHETIC-QUARANTINE-OWNER"
    private let oldName = "legacy-origin.jsonl"
    private let beforeUnix: UInt32 = 1_797_600_000
    private let afterUnix: UInt32 = 1_797_600_600
    private let maximumTrialFile = 1_048_576

    private func newRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("strap-origin-trial-" + UUID().uuidString)
        guard url.path.withCString({ mkdir($0, mode_t(0o700)) }) == 0 else { throw TrialFailure.invalid }
        return url
    }
    private func directory(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        guard url.path.withCString({ mkdir($0, mode_t(0o700)) }) == 0 else { throw TrialFailure.invalid }
        return url
    }
    private func digest(_ data: Data) -> A.Identity {
        .init(bytes: Int64(data.count), sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    private func fileIdentity(_ url: URL) throws -> A.Identity {
        let record = try PersistenceDiagnostics.fileRecord(url, relativePath: url.lastPathComponent)
        return .init(bytes: Int64(record.bytes), sha256: record.sha256)
    }
    private func sample(_ unix: UInt32, hr: UInt8) throws -> V18Sample {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0x2F; bytes[1] = 18; bytes[14] = hr; bytes[15] = 1
        bytes[16] = UInt8(900 & 255); bytes[17] = UInt8(900 >> 8)
        for i in 0..<4 { bytes[7+i] = UInt8(truncatingIfNeeded: unix >> (8*i)) }
        let line = try JSONSerialization.data(withJSONObject: ["frame": ["inner": bytes.map { String(format: "%02x", $0) }.joined()]])
        return try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(line))
    }
    // Same synthetic valid wire fixtures used by the existing replay tests.
    private func wire(_ unix: UInt32, sequence: UInt32) throws -> Data {
        var inner = [UInt8](repeating: 0, count: 76)
        inner[0] = 0x2F; inner[1] = 26; inner[15] = 11
        for i in 0..<4 {
            inner[3+i] = UInt8(truncatingIfNeeded: sequence >> (8*i))
            inner[7+i] = UInt8(truncatingIfNeeded: unix >> (8*i))
        }
        let packet = Gen5Frame.build(inner)
        let split = max(1, packet.count / 2)
        var data = Data()
        for part in [Array(packet.prefix(split)), Array(packet.dropFirst(split))] {
            data.append(try JSONSerialization.data(withJSONObject: [
                "uuid": "history", "chunk": part.map { String(format: "%02x", $0) }.joined()
            ]))
            data.append(0x0A)
        }
        return data
    }

    private func node(_ fd: Int32) throws -> R.Node {
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw TrialFailure.invalid }
        return .init(device: UInt64(truncatingIfNeeded: s.st_dev), inode: UInt64(truncatingIfNeeded: s.st_ino))
    }
    private func stamp(_ fd: Int32) throws -> R.Stamp {
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), s.st_nlink == 1,
              let bytes = Int64(exactly: s.st_size), bytes >= 0 else { throw TrialFailure.invalid }
        return .init(node: .init(device: UInt64(truncatingIfNeeded: s.st_dev), inode: UInt64(truncatingIfNeeded: s.st_ino)),
                     bytes: bytes, modifiedSeconds: Int64(s.st_mtimespec.tv_sec), modifiedNanos: Int64(s.st_mtimespec.tv_nsec),
                     changeSeconds: Int64(s.st_ctimespec.tv_sec), changeNanos: Int64(s.st_ctimespec.tv_nsec), links: Int64(s.st_nlink))
    }
    private func openRoot(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw TrialFailure.invalid }
        return fd
    }
    private func pathParts(_ path: String) throws -> [String] {
        let result = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard path.utf8.count <= 1024, result.count >= 2, result.count <= 16,
              result.first == "captures", result.allSatisfy(P.safeComponent) else { throw TrialFailure.invalid }
        return result
    }
    /// Fresh destination directories are exclusively created in our own
    /// synthetic root. Existing source directories are read, never adopted
    /// for mutation. No cleanup authority is derived from an inferred name.
    private func endParent(root fd: Int32, fields: [String], create: Bool) throws -> Int32 {
        var current = dup(fd)
        guard current >= 0 else { throw TrialFailure.invalid }
        do {
            let rootNode = try node(fd)
            for component in fields.dropLast() {
                guard P.safeComponent(component) else { throw TrialFailure.invalid }
                if create {
                    guard component.withCString({ mkdirat(current, $0, mode_t(0o700)) }) == 0 else {
                        throw TrialFailure.conflict
                    }
                }
                let next = component.withCString { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                guard next >= 0 else { throw TrialFailure.invalid }
                do {
                    guard try node(next).device == rootNode.device else { throw TrialFailure.invalid }
                } catch { close(next); throw error }
                close(current); current = next
            }
            return current
        } catch { close(current); throw error }
    }
    private func requireAbsent(_ fd: Int32, _ leaf: String) throws {
        var s = stat()
        let rc = leaf.withCString { fstatat(fd, $0, &s, AT_SYMLINK_NOFOLLOW) }
        guard rc != 0, errno == ENOENT else { throw TrialFailure.conflict }
    }
    private func opened(_ parent: Int32, _ leaf: String, create: Bool = false) throws -> FileHandle {
        guard P.safeComponent(leaf) else { throw TrialFailure.invalid }
        let flags = O_NOFOLLOW | O_NONBLOCK | (create ? (O_RDWR | O_CREAT | O_EXCL) : O_RDONLY)
        let fd: Int32
        if create { fd = leaf.withCString { openat(parent, $0, flags, mode_t(0o600)) } }
        else { fd = leaf.withCString { openat(parent, $0, flags) } }
        guard fd >= 0 else { throw TrialFailure.invalid }
        do { _ = try stamp(fd) }
        catch { close(fd); throw error }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    private func exactRead(_ handle: FileHandle) throws -> (Data, R.Stamp) {
        let before = try stamp(handle.fileDescriptor)
        guard before.bytes <= Int64(maximumTrialFile) else { throw TrialFailure.invalid }
        try handle.seek(toOffset: 0)
        var data = Data()
        while Int64(data.count) < before.bytes {
            guard let part = try handle.read(upToCount: Int(min(65_536, before.bytes - Int64(data.count)))),
                  !part.isEmpty else { throw TrialFailure.invalid }
            data.append(part)
        }
        guard Int64(data.count) == before.bytes, try stamp(handle.fileDescriptor) == before else { throw TrialFailure.invalid }
        return (data, before)
    }
    private func checkEntry(_ parent: Int32, _ leaf: String, expected: R.Stamp) throws {
        let handle = try opened(parent, leaf)
        defer { try? handle.close() }
        guard try stamp(handle.fileDescriptor) == expected else { throw TrialFailure.invalid }
    }
    private func writeExclusive(_ parent: Int32, _ leaf: String, bytes: Data) throws -> R.Stamp {
        try requireAbsent(parent, leaf)
        let handle = try opened(parent, leaf, create: true)
        defer { try? handle.close() }
        let birth = try stamp(handle.fileDescriptor)
        guard birth.bytes == 0 else { throw TrialFailure.invalid }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        let (saved, final) = try exactRead(handle)
        guard saved == bytes, final.node == birth.node else { throw TrialFailure.invalid }
        try checkEntry(parent, leaf, expected: final)
        return final
    }
    private func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private func readSealed(_ directory: URL, _ leaf: String, expected: A.Identity, root: R.Node) throws -> R.SealedBytes {
        let fd = try openRoot(directory)
        defer { close(fd) }
        guard try node(fd) == root else { throw TrialFailure.invalid }
        let handle = try opened(fd, leaf)
        defer { try? handle.close() }
        let (bytes, stamp) = try exactRead(handle)
        guard digest(bytes) == expected else { throw TrialFailure.invalid }
        try checkEntry(fd, leaf, expected: stamp)
        return .init(bytes: bytes, expectedIdentity: expected)
    }

    private func stage(_ backup: URL, support: URL) throws -> (URL, A.Advisory) {
        let preview = try StrapBackup.inspect(backup)
        defer { StrapBackup.discard(preview) }
        try StrapBackup.stage(preview, support: support)
        let root = support.appendingPathComponent("restore-pending-v1", isDirectory: true)
        let marker = root.appendingPathComponent("restore-stage.json")
        let raw = try Data(contentsOf: marker)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let stageID = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(obj["stageID"] as? String)))
        let expected = A.ExpectedStage(stageID: stageID, root: try A.observeRoot(root),
            manifest: try fileIdentity(root.appendingPathComponent("manifest.json")),
            stageMarker: try fileIdentity(marker),
            preflightMarker: try fileIdentity(root.appendingPathComponent("restore-preflight.json")),
            history: try fileIdentity(root.appendingPathComponent("history.sqlite")))
        // Bind staged observations to the original inspected package, not
        // merely to its newly created sibling files and preflight marker.
        let historyRecords = preview.manifest.files.filter { $0.path == "history.sqlite" }
        guard historyRecords.count == 1, let originalHistory = historyRecords.first,
              let observedHistory = expected.history,
              expected.manifest.sha256 == preview.manifestSHA256,
              observedHistory.bytes == Int64(originalHistory.bytes),
              observedHistory.sha256 == originalHistory.sha256 else { throw TrialFailure.invalid }
        let advisory = try A.provePrivateStage(root: root, expected: expected, locals: [:], existingInert: [:])
        return (root, advisory)
    }

    private struct Trial {
        let prepared: R.PreparedIntent
        let copyBook: R.SealedBytes
        let entry: R.Entry
        let published: R.FileObservation
        let ledgerPath: String
        let ledger: R.SealedBytes
        let token: UUID
    }

    /// Actual exclusive synthetic file copy and receipt readback. A separate
    /// production descriptor/transaction/ledger integration is still needed.
    /// No paths outside the fresh test destination or its private journal.
    private func quarantine(stage source: URL, advisory: A.Advisory, documents: URL,
                            journal: URL, token: UUID) throws -> Trial {
        guard advisory.proposed.count == 1, let item = advisory.proposed.first,
              case .quarantine(_) = item.disposition, item.inertReceipts.count == 1,
              let rawID = advisory.captureRecords[item.sourcePath],
              let sourceStamp = advisory.sourceStamps[item.sourcePath] else { throw TrialFailure.invalid }
        let sourceFields = try pathParts(item.sourcePath), targetFields = try pathParts(item.targetPath)
        let srcRoot = try openRoot(source)
        defer { close(srcRoot) }
        let dstRoot = try openRoot(documents)
        defer { close(dstRoot) }
        let journalFD = try openRoot(journal)
        defer { close(journalFD) }
        let sourceRootID = try node(srcRoot), destinationRootID = try node(dstRoot)
        guard sourceRootID == R.Node(advisory.expectation.root), sourceRootID != destinationRootID else { throw TrialFailure.invalid }
        let srcParent = try endParent(root: srcRoot, fields: sourceFields, create: false)
        defer { close(srcParent) }
        let sourceParentID = try node(srcParent)
        let journalRootID = try node(journalFD)
        let dstParent = try endParent(root: dstRoot, fields: targetFields, create: true)
        defer { close(dstParent) }
        let parentID = try node(dstParent)
        let sourceLeaf = try XCTUnwrap(sourceFields.last), targetLeaf = try XCTUnwrap(targetFields.last)
        try requireAbsent(dstParent, targetLeaf)
        let parentPath = targetFields.dropLast().joined(separator: "/")
        let baseline = R.Baseline(path: item.targetPath, root: destinationRootID, parentPath: parentPath,
                                  parent: parentID, kind: .absent, existing: nil)
        let p = try R.prepareIntent(advisory: advisory, restoreToken: token, destinationRoot: destinationRootID,
            baselines: [item.targetPath: baseline], retainedPrivateOrigins: [:])
        let entry = try XCTUnwrap(p.intent.entries.first), temporary = try XCTUnwrap(entry.temporaryPath)
        let tempLeaf = try XCTUnwrap(try pathParts(temporary).last)
        XCTAssertEqual(try pathParts(temporary).dropLast().joined(separator: "/"), parentPath)

        // Exact sealed map, independently retained in this synthetic trial,
        // before any output bytes. No imported file can add a removal list.
        _ = try writeExclusive(journalFD, "intent-v3.json", bytes: p.sealed.bytes)
        _ = try writeExclusive(journalFD, "intent-seal.json", bytes: json(p.sealed.expectedIdentity))
        let rereadIntent = try readSealed(journal, "intent-v3.json", expected: p.sealed.expectedIdentity, root: journalRootID)
        _ = try R.validateIntent(rereadIntent, against: advisory, restoreToken: token,
                                 destinationRoot: destinationRootID, retainedPrivateOrigins: [:])

        let input = try opened(srcParent, sourceLeaf)
        defer { try? input.close() }
        guard try stamp(input.fileDescriptor) == R.Stamp(sourceStamp) else { throw TrialFailure.invalid }
        try requireAbsent(dstParent, tempLeaf)
        let output = try opened(dstParent, tempLeaf, create: true)
        defer { try? output.close() }
        let birthStamp = try stamp(output.fileDescriptor)
        guard birthStamp.bytes == 0 else { throw TrialFailure.invalid }
        let birth = R.Birth(path: temporary, root: destinationRootID, parent: parentID, openedEmpty: birthStamp)
        // Original writable descriptor observation before bytes. The actual
        // durable partial-copy protocol is not implemented by this test.
        _ = try writeExclusive(journalFD, "birth.json", bytes: json(birth))

        let (rawBytes, sourceAfter) = try exactRead(input)
        guard digest(rawBytes) == rawID, sourceAfter == R.Stamp(sourceStamp) else { throw TrialFailure.invalid }
        try checkEntry(srcParent, sourceLeaf, expected: sourceAfter)
        try output.write(contentsOf: rawBytes)
        try output.synchronize()
        let (completedBytes, completedStamp) = try exactRead(output)
        guard digest(completedBytes) == rawID, completedStamp.node == birthStamp.node else { throw TrialFailure.invalid }
        try checkEntry(dstParent, tempLeaf, expected: completedStamp)
        let completed = R.FileObservation(path: temporary, root: destinationRootID, parent: parentID,
                                          identity: rawID, stamp: completedStamp)

        try requireAbsent(dstParent, targetLeaf)
        guard try node(dstRoot) == destinationRootID, try node(dstParent) == parentID,
              try A.observeRoot(source) == advisory.expectation.root,
              try R.Node(A.observeRoot(documents)) == destinationRootID else { throw TrialFailure.invalid }
        let rc = tempLeaf.withCString { from in
            targetLeaf.withCString { to in renameatx_np(dstParent, from, dstParent, to, UInt32(RENAME_EXCL)) }
        }
        guard rc == 0 else { throw TrialFailure.conflict }
        let (publishedBytes, publishedStamp) = try exactRead(output)
        guard digest(publishedBytes) == rawID, publishedStamp.node == birthStamp.node else { throw TrialFailure.invalid }
        try checkEntry(dstParent, targetLeaf, expected: publishedStamp)
        try requireAbsent(dstParent, tempLeaf)
        let sourceParentAgain = try endParent(root: srcRoot, fields: sourceFields, create: false)
        defer { close(sourceParentAgain) }
        let targetParentAgain = try endParent(root: dstRoot, fields: targetFields, create: false)
        defer { close(targetParentAgain) }
        guard try node(sourceParentAgain) == sourceParentID, try node(targetParentAgain) == parentID,
              try A.observeRoot(source) == advisory.expectation.root,
              try R.Node(A.observeRoot(documents)) == destinationRootID else { throw TrialFailure.invalid }
        try checkEntry(sourceParentAgain, sourceLeaf, expected: sourceAfter)
        try checkEntry(targetParentAgain, targetLeaf, expected: publishedStamp)
        let published = R.FileObservation(path: item.targetPath, root: destinationRootID, parent: parentID,
                                          identity: rawID, stamp: publishedStamp)
        let evidence = R.CopyEvidence(entryID: entry.entryID, birth: birth, completed: completed, published: published)
        let book = try R.sealCopyBook([evidence], intent: p)
        _ = try writeExclusive(journalFD, "copy-book-v3.json", bytes: book.bytes)
        _ = try writeExclusive(journalFD, "copy-book-seal.json", bytes: json(book.expectedIdentity))

        let origin = try XCTUnwrap(item.inertReceipts.first)
        let ledger = try XCTUnwrap(p.privateOrigins[origin.originID])
        // Synthetic sidecar only: actual production private storage, backup
        // pairing, diagnostic exclusion and corruption salvage remain HOLD.
        let ledgerLeaf = "origin-" + origin.originID + ".json"
        _ = try writeExclusive(dstParent, ledgerLeaf, bytes: ledger.bytes)
        return .init(prepared: p, copyBook: try readSealed(journal, "copy-book-v3.json", expected: book.expectedIdentity, root: journalRootID),
                     entry: entry, published: published, ledgerPath: parentPath + "/" + ledgerLeaf, ledger: ledger, token: token)
    }

    private func currentSlots(_ trial: Trial, documents: URL) throws -> R.CurrentSlots {
        let fields = try pathParts(trial.entry.targetPath)
        let root = try openRoot(documents)
        defer { close(root) }
        let parent = try endParent(root: root, fields: fields, create: false)
        defer { close(parent) }
        let rootID = try node(root), parentID = try node(parent)
        let temp = try XCTUnwrap(trial.entry.temporaryPath)
        try requireAbsent(parent, try XCTUnwrap(try pathParts(temp).last))
        let leaf = try XCTUnwrap(fields.last), handle = try opened(parent, leaf)
        defer { try? handle.close() }
        let (bytes, stamp) = try exactRead(handle)
        try checkEntry(parent, leaf, expected: stamp)
        return .init(temporary: .absent(path: temp, root: rootID, parent: parentID),
                     target: .file(.init(path: trial.entry.targetPath, root: rootID, parent: parentID,
                                         identity: digest(bytes), stamp: stamp)))
    }

    private func assertInert(_ db: HistoryDatabase, documents: URL, before: V18Sample,
                             trial: Trial, raw: Data, owner: String) throws {
        XCTAssertEqual(try Data(contentsOf: documents.appendingPathComponent(trial.entry.targetPath)), raw)
        let ledgerBytes = try Data(contentsOf: documents.appendingPathComponent(trial.ledgerPath))
        XCTAssertEqual(ledgerBytes, trial.ledger.bytes)
        let ledger = try XCTUnwrap(try JSONSerialization.jsonObject(with: ledgerBytes) as? [String: Any])
        let historical = try XCTUnwrap(ledger["historical"] as? [String: Any])
        XCTAssertEqual(ledger["authority"] as? String, "descriptive-only")
        XCTAssertEqual(historical["source"] as? String, owner)
        XCTAssertEqual(historical["prefixBytes"] as? Int, 0)
        XCTAssertNil(historical["prefixSHA256"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: documents.appendingPathComponent("captures/" + oldName).path))
        for _ in 0..<2 {
            // Even a stale positive resolver for any basename must be unable
            // to see or certify the nested evidence.
            let audit = try HistoricalCaptureRecovery.replayIntoAudited(
                directory: documents.appendingPathComponent("captures"), database: db,
                rebuildOpticalBeforeReturn: false, sourceResolver: { _ in owner })
            XCTAssertTrue(audit.completed)
            XCTAssertEqual(audit.filesProcessed, 0)
            XCTAssertEqual(audit.recoveredRevisionFrames, 0)
            XCTAssertNil(try db.captureInventoryEntry(filename: oldName))
            XCTAssertNil(try db.captureInventoryEntry(filename: "capture.jsonl"))
            XCTAssertEqual(try db.revisionEvidenceCounts(source: owner)[26] ?? 0, 0)
            XCTAssertEqual(try db.samples(from: Int(beforeUnix), through: Int(afterUnix)), [before])
        }
    }

    func testActualDatedSyntheticQuarantineCopyRebackupAndReplayRemainInert() throws {
        let fm = FileManager.default, root = try newRoot()
        defer { try? fm.removeItem(at: root) }
        let suite = "SyntheticQuarantineTrial-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let support = try directory(root, "source-support"), documents = try directory(root, "source-documents")
        let captures = try directory(documents, "captures"), exports = try directory(root, "exports")
        let before = try sample(beforeUnix, hr: 67), after = try sample(afterUnix, hr: 72)
        let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        try database.commit([before])
        var raw = try wire(beforeUnix, sequence: 1)
        raw.append(try wire(beforeUnix + 1, sequence: 2))
        try raw.write(to: captures.appendingPathComponent(oldName))
        try database.registerCaptureSource(filename: oldName, source: owner)
        let old = try PersistenceDiagnostics.write(support: support, documents: documents, preferences: [:],
            destinationDirectory: exports, fullBackup: true, defaults: defaults)
        let oldIdentity = try fileIdentity(old)
        // A later live sample cannot alter the earlier immutable package.
        try database.commit([after])
        XCTAssertThrowsError(try BackupCaptureVerification.prepare(directory: captures, database: database, registry: [:]))
        XCTAssertEqual(try fileIdentity(old), oldIdentity)
        let original = try XCTUnwrap(database.captureInventoryEntry(filename: oldName))
        XCTAssertEqual(original.prefixBytes, 0); XCTAssertNil(original.prefixSha256)

        let stagedSupport = try directory(root, "old-stage")
        let (sourceStage, advisory) = try stage(old, support: stagedSupport)
        XCTAssertEqual(advisory.proposed.first?.disposition, .quarantine(.historicalProofMissing))
        XCTAssertEqual(advisory.census.rows.first?.source, owner)
        let targetSupport = try directory(root, "trial-support"), targetDocs = try directory(root, "trial-documents")
        let journal = try directory(root, "trial-journal"), token = UUID()
        let targetDB = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        var copied: Trial?
        // Real raw history merge, deliberately NOT the unsafe legacy
        // revisionArchive owner import or app activation route.
        try targetDB.restoreMissing(token: token.uuidString, stream: { accept in
            try HistoryDatabase.withVerifiedStandaloneRestoreSource(sourceStage.appendingPathComponent("history.sqlite")) { oldDB in
                try oldDB.forEachSampleBatch(from: Int.min, through: Int.max, batchSize: 128, accept)
            }
        }) {
            copied = try quarantine(stage: sourceStage, advisory: advisory, documents: targetDocs, journal: journal, token: token)
        }
        let trial = try XCTUnwrap(copied)
        XCTAssertEqual(try targetDB.metadata("restore:" + token.uuidString), "committed")
        XCTAssertEqual(try R.assessRollback(intent: trial.prepared, copyBook: trial.copyBook,
            transaction: .verifiedCommitted(token: token, intent: trial.prepared.sealed.expectedIdentity),
            current: [trial.entry.entryID: try currentSlots(trial, documents: targetDocs)]).first?.status, .preserveCommitted)
        try assertInert(targetDB, documents: targetDocs, before: before, trial: trial, raw: raw, owner: owner)
        XCTAssertEqual(try fileIdentity(old), oldIdentity)
        XCTAssertEqual(try Data(contentsOf: captures.appendingPathComponent(oldName)), raw)
        XCTAssertEqual(try database.captureInventoryEntry(filename: oldName), original)

        // Actual production full producer and ordinary restore of the new
        // already-inert synthetic archive. This proves presence when BOTH
        // files exist, not future mandatory ledger completeness/privacy.
        let rebackup = try PersistenceDiagnostics.write(support: targetSupport, documents: targetDocs, preferences: [:],
            destinationDirectory: exports, fullBackup: true, defaults: defaults)
        let preview = try StrapBackup.inspect(rebackup)
        defer { StrapBackup.discard(preview) }
        let rawRecord = try XCTUnwrap(preview.manifest.files.first { $0.path == trial.entry.targetPath })
        let ledgerRecord = try XCTUnwrap(preview.manifest.files.first { $0.path == trial.ledgerPath })
        XCTAssertEqual(rawRecord.sha256, trial.entry.identity.sha256)
        XCTAssertEqual(Int64(rawRecord.bytes), trial.entry.identity.bytes)
        XCTAssertEqual(ledgerRecord.sha256, trial.ledger.expectedIdentity.sha256)
        XCTAssertEqual(Int64(ledgerRecord.bytes), trial.ledger.expectedIdentity.bytes)
        let secondSupport = try directory(root, "second-support"), secondDocs = try directory(root, "second-documents")
        try StrapBackup.stage(preview, support: secondSupport)
        try StrapBackup.activatePending(support: secondSupport, documents: secondDocs, defaults: defaults)
        let secondDB = try HistoryDatabase(url: secondSupport.appendingPathComponent("strap-history-v18.sqlite"))
        try assertInert(secondDB, documents: secondDocs, before: before, trial: trial, raw: raw, owner: owner)
        XCTAssertEqual(try database.samples(from: Int(beforeUnix), through: Int(afterUnix)), [before, after])
        XCTAssertEqual(try fileIdentity(old), oldIdentity)
        // Old manifest capture time is the actual source archive date, not
        // a newly fabricated current receipt or the later rebackup time.
        let oldReadback = try StrapBackup.inspect(old)
        defer { StrapBackup.discard(oldReadback) }
        XCTAssertEqual(advisory.capturedAt, oldReadback.manifest.createdAt)
    }

    func testActualFailedSyntheticTransactionOnlyReviewsExactHeldPublishedCopy() throws {
        let fm = FileManager.default, root = try newRoot()
        defer { try? fm.removeItem(at: root) }
        let suite = "SyntheticQuarantineRollback-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let support = try directory(root, "source-support"), docs = try directory(root, "source-documents")
        let captures = try directory(docs, "captures"), exports = try directory(root, "exports")
        let before = try sample(beforeUnix, hr: 67)
        let sourceDB = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        try sourceDB.commit([before])
        let raw = try wire(beforeUnix, sequence: 1)
        try raw.write(to: captures.appendingPathComponent(oldName))
        try sourceDB.registerCaptureSource(filename: oldName, source: owner)
        let old = try PersistenceDiagnostics.write(support: support, documents: docs, preferences: [:],
            destinationDirectory: exports, fullBackup: true, defaults: defaults)
        let oldIdentity = try fileIdentity(old)
        let (sourceStage, advisory) = try stage(old, support: directory(root, "stage"))
        let targetSupport = try directory(root, "target-support"), targetDocs = try directory(root, "target-documents")
        let journal = try directory(root, "journal"), token = UUID()
        let db = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        var copied: Trial?
        do {
            try db.restoreMissing(token: token.uuidString, stream: { accept in
                try HistoryDatabase.withVerifiedStandaloneRestoreSource(sourceStage.appendingPathComponent("history.sqlite")) { oldDB in
                    try oldDB.forEachSampleBatch(from: Int.min, through: Int.max, batchSize: 128, accept)
                }
            }) {
                copied = try quarantine(stage: sourceStage, advisory: advisory, documents: targetDocs, journal: journal, token: token)
                throw TrialFailure.intentionalRollback
            }
            XCTFail("Synthetic transaction should roll back")
        } catch TrialFailure.intentionalRollback {}
        let trial = try XCTUnwrap(copied)
        // Positive test fact: this exact controlled transaction threw and
        // returned to autocommit without its marker or sample. Not mere
        // marker absence as production ownership/rollback authority.
        XCTAssertTrue(try db.rolledBackRestore(token: token.uuidString))
        XCTAssertTrue(try db.samples(from: Int(beforeUnix), through: Int(afterUnix)).isEmpty)
        let uncommitted = R.TransactionObservation.verifiedUncommitted(token: token, intent: trial.prepared.sealed.expectedIdentity)
        let current = try currentSlots(trial, documents: targetDocs)
        XCTAssertEqual(try R.assessRollback(intent: trial.prepared, copyBook: trial.copyBook,
            transaction: uncommitted, current: [trial.entry.entryID: current]).first?.status, .reviewOwnedPublished)
        XCTAssertEqual(try R.assessRollback(intent: trial.prepared, copyBook: nil,
            transaction: uncommitted, current: [trial.entry.entryID: current]).first?.status, .holdUnreceipted)

        // Actual exclusive publish cannot overwrite an existing destination,
        // even in this disposable fixture. Leave the unrelated bytes alone.
        let targetFields = try pathParts(trial.entry.targetPath)
        let rootFD = try openRoot(targetDocs)
        defer { close(rootFD) }
        let parentFD = try endParent(root: rootFD, fields: targetFields, create: false)
        defer { close(parentFD) }
        let collisionLeaf = "unrelated-collision.partial"
        let collision = Data("synthetic unrelated bytes".utf8)
        _ = try writeExclusive(parentFD, collisionLeaf, bytes: collision)
        let targetLeaf = try XCTUnwrap(targetFields.last)
        let collisionResult = collisionLeaf.withCString { from in
            targetLeaf.withCString { to in renameatx_np(parentFD, from, parentFD, to, UInt32(RENAME_EXCL)) }
        }
        XCTAssertNotEqual(collisionResult, 0)
        let destination = targetDocs.appendingPathComponent(trial.entry.targetPath)
        XCTAssertEqual(try Data(contentsOf: destination), raw)
        let collisionHandle = try opened(parentFD, collisionLeaf)
        defer { try? collisionHandle.close() }
        XCTAssertEqual(try exactRead(collisionHandle).0, collision)

        // Actual changed same-size synthetic output cannot be "owned" by
        // its expected path or old receipt. Preserve it; no unlink/rollback.
        var changed = raw; changed[changed.startIndex] ^= 1
        try changed.write(to: destination)
        XCTAssertEqual(try R.assessRollback(intent: trial.prepared, copyBook: trial.copyBook,
            transaction: uncommitted, current: [trial.entry.entryID: try currentSlots(trial, documents: targetDocs)]).first?.status,
            .holdObservationMismatch)
        XCTAssertEqual(try Data(contentsOf: destination), changed)
        XCTAssertEqual(try Data(contentsOf: targetDocs.appendingPathComponent(trial.ledgerPath)), trial.ledger.bytes)
        XCTAssertEqual(try Data(contentsOf: captures.appendingPathComponent(oldName)), raw)
        XCTAssertEqual(try fileIdentity(old), oldIdentity)
    }

    func testIndependentPositivelyAttestedSyntheticCurrentSnapshotRestoresBothSecondsOnce() throws {
        let fm = FileManager.default, root = try newRoot()
        defer { try? fm.removeItem(at: root) }
        let suite = "SyntheticPositiveHistory-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let support = try directory(root, "source-support"), docs = try directory(root, "source-documents")
        let captures = try directory(docs, "captures"), exports = try directory(root, "exports")
        let before = try sample(beforeUnix, hr: 67), after = try sample(afterUnix, hr: 72)
        let db = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        try db.commit([before, after])
        // Independent source, not a rehash of the prefixless historical file.
        // Attest each actual synthetic file at creation before backup.
        for (name, unix, sequence) in [("before.jsonl", beforeUnix, UInt32(1)), ("after.jsonl", afterUnix, UInt32(2))] {
            let file = captures.appendingPathComponent(name)
            let raw = try wire(unix, sequence: sequence)
            try raw.write(to: file)
            let verified = try HistoryDatabase.verifiedPrefixSnapshot(
                of: file, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(raw.count))
            try db.checkpointCaptureFileMetadata(filename: name, source: owner, fileSize: verified.fileSize,
                modifiedUnix: Double(unix), prefixBytes: verified.prefixBytes, prefixSha256: verified.prefixSha256,
                status: "closed", priorPrefixVerified: true)
        }
        let fence = try BackupCaptureVerification.prepare(directory: captures, database: db, registry: [:])
        let backup = try PersistenceDiagnostics.write(support: support, documents: docs,
            preferenceSource: { .dictionary([:]) }, destinationDirectory: exports,
            fullBackup: true, defaults: defaults, backupCaptureVerification: fence)
        let preview = try StrapBackup.inspect(backup)
        defer { StrapBackup.discard(preview) }
        let targetSupport = try directory(root, "target-support"), targetDocs = try directory(root, "target-documents")
        try StrapBackup.stage(preview, support: targetSupport)
        try StrapBackup.activatePending(support: targetSupport, documents: targetDocs, defaults: defaults)
        let restored = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        for _ in 0..<2 {
            let audit = try HistoricalCaptureRecovery.replayIntoAudited(
                directory: targetDocs.appendingPathComponent("captures"), database: restored,
                rebuildOpticalBeforeReturn: false, sourceResolver: { _ in nil })
            XCTAssertTrue(audit.completed)
            XCTAssertEqual(try restored.samples(from: Int(beforeUnix), through: Int(afterUnix)), [before, after])
            XCTAssertEqual(try restored.revisionEvidenceCounts(source: owner)[26], 2)
        }
        for name in ["before.jsonl", "after.jsonl"] {
            XCTAssertEqual(try restored.attributedSource(forCapture: name), owner)
            XCTAssertEqual(try Data(contentsOf: targetDocs.appendingPathComponent("captures/" + name)),
                           try Data(contentsOf: captures.appendingPathComponent(name)))
        }
    }

    private func setSyntheticCaptureMtime(_ file: URL, seconds: Int, nanos: Int) throws {
        let fd = open(file.path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { throw TrialFailure.invalid }
        defer { close(fd) }
        var disk = stat()
        guard fstat(fd, &disk) == 0, (disk.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              disk.st_nlink == 1 else { throw TrialFailure.invalid }
        let times = [disk.st_atimespec, timespec(tv_sec: seconds, tv_nsec: nanos)]
        let result: Int32 = times.withUnsafeBufferPointer { buffer in
            guard let address = buffer.baseAddress else { return -1 }
            return futimens(fd, address)
        }
        guard result == 0 else { throw TrialFailure.invalid }
    }

    /// Use the real full-snapshot producer with its existing directory
    /// packager seam. ZIP extraction/materialization that loses an original
    /// owner-confirmed mtime must remain a conservative HOLD; a verified
    /// directory package can retain the positive closed file attestation.
    private func ownerConfirmedPackage(root: URL, label: String, defaults: UserDefaults,
                                       missingHistoricalTime: Bool = false) throws -> (URL, Data, Double) {
        let support = try directory(root, label + "-source-support")
        let docs = try directory(root, label + "-source-documents")
        let captures = try directory(docs, "captures")
        let exports = try directory(root, label + "-exports")
        let name = "owner-confirmed.jsonl"
        let relative = "captures/" + name
        let file = captures.appendingPathComponent(name)
        let raw = try wire(beforeUnix, sequence: 77)
        try raw.write(to: file)
        // Far from the current write time, at a nonintegral native second.
        try setSyntheticCaptureMtime(file, seconds: Int(beforeUnix) - 60, nanos: 123_456_789)
        let expected = digest(raw)
        let (_, originalStamp) = try A.observeExactLocalCaptureStamp(documents: docs, path: relative, expected: expected)
        XCTAssertEqual(originalStamp.modifiedSeconds, Int64(beforeUnix) - 60)
        XCTAssertEqual(originalStamp.modifiedNanos, 123_456_789)
        let db = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        try db.commit([sample(beforeUnix, hr: 67)])
        try db.registerCaptureSource(filename: name, source: owner, confidence: "owner_confirmed_same_band")
        let prior = try HistoryDatabase.verifiedPrefixSnapshot(of: file, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: Int64(raw.count))
        let historic = missingHistoricalTime ? 0 : originalStamp.modifiedUnix
        try db.checkpointCaptureFileMetadata(filename: name, source: owner, fileSize: prior.fileSize,
            modifiedUnix: historic, prefixBytes: prior.prefixBytes, prefixSha256: prior.prefixSha256,
            status: "closed", priorPrefixVerified: true)
        let recorded = try XCTUnwrap(db.captureInventoryEntry(filename: name))
        XCTAssertEqual(recorded.sourceConfidence, "owner_confirmed_same_band")
        XCTAssertEqual(recorded.modifiedUnix, historic)
        let fence = try BackupCaptureVerification.prepare(directory: captures, database: db, registry: [:])
        let packaged = root.appendingPathComponent(label + "-verified-directory")
        let archive = try PersistenceDiagnostics.write(support: support, documents: docs,
            preferenceSource: { .dictionary([:]) }, destinationDirectory: exports, fullBackup: true,
            defaults: defaults, backupCaptureVerification: fence, packager: { folder, _ in
                try FileManager.default.copyItem(at: folder, to: packaged)
                return packaged
            })
        XCTAssertEqual(archive, packaged)
        XCTAssertEqual(try Data(contentsOf: file), raw)
        XCTAssertEqual(try db.captureInventoryEntry(filename: name), recorded)
        XCTAssertEqual(try A.observeExactLocalCaptureStamp(documents: docs, path: relative, expected: expected).1, originalStamp)
        return (archive, raw, historic)
    }

    func testOwnerConfirmedRestorePreservesOriginalMtimeThroughReplayAndRepeatImport() throws {
        let fm = FileManager.default, root = try newRoot()
        defer { try? fm.removeItem(at: root) }
        let suite = "OwnerConfirmedExactMtime-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (archive, raw, historic) = try ownerConfirmedPackage(root: root, label: "positive", defaults: defaults)
        let target = try directory(root, "target-support"), docs = try directory(root, "target-documents")
        let relative = "captures/owner-confirmed.jsonl", name = "owner-confirmed.jsonl"
        let preview = try StrapBackup.validate(archive)
        try StrapBackup.stage(preview, support: target)
        let pending = target.appendingPathComponent("restore-pending-v1")
        XCTAssertTrue(fm.fileExists(atPath: pending.appendingPathComponent(RestoreCaptureActivationAdmission.receiptName).path))
        let (_, stagedStamp) = try A.observeExactLocalCaptureStamp(documents: pending, path: relative, expected: digest(raw))
        XCTAssertLessThanOrEqual(abs(stagedStamp.modifiedUnix - historic), 0.001)
        try StrapBackup.activatePending(support: target, documents: docs, defaults: defaults)
        let (_, installedStamp) = try A.observeExactLocalCaptureStamp(documents: docs, path: relative, expected: digest(raw))
        XCTAssertEqual(installedStamp.modifiedSeconds, stagedStamp.modifiedSeconds)
        XCTAssertEqual(installedStamp.modifiedNanos, stagedStamp.modifiedNanos)
        let db = try HistoryDatabase(url: target.appendingPathComponent("strap-history-v18.sqlite"))
        let installed = try XCTUnwrap(db.captureInventoryEntry(filename: name))
        XCTAssertEqual(installed.sourceConfidence, "owner_confirmed_same_band")
        XCTAssertEqual(installed.modifiedUnix, historic)
        XCTAssertEqual(installed.prefixBytes, Int64(raw.count))
        XCTAssertEqual(installed.prefixSha256, digest(raw).sha256)

        for _ in 0..<2 {
            let audit = try HistoricalCaptureRecovery.replayIntoAudited(directory: docs.appendingPathComponent("captures"),
                database: db, rebuildOpticalBeforeReturn: false, sourceResolver: { _ in nil })
            XCTAssertTrue(audit.completed)
            XCTAssertEqual(audit.skippedChangedOrReplacedFiles, 0)
            XCTAssertEqual(try db.revisionEvidenceCounts(source: owner)[26], 1)
            XCTAssertEqual(try db.attributedSource(forCapture: name), owner)
        }
        let completed = try XCTUnwrap(db.captureInventoryEntry(filename: name))
        XCTAssertTrue(completed.revisionComplete)
        XCTAssertEqual(completed.sourceConfidence, "owner_confirmed_same_band")
        let preserved = try A.observeExactLocalCaptureStamp(documents: docs, path: relative, expected: digest(raw)).1
        try StrapBackup.stage(try StrapBackup.validate(archive), support: target)
        try StrapBackup.activatePending(support: target, documents: docs, defaults: defaults)
        XCTAssertEqual(try A.observeExactLocalCaptureStamp(documents: docs, path: relative, expected: digest(raw)).1, preserved)
        XCTAssertEqual(try db.captureInventoryEntry(filename: name), completed)
        let repeatAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: docs.appendingPathComponent("captures"),
            database: db, rebuildOpticalBeforeReturn: false, sourceResolver: { _ in nil })
        XCTAssertEqual(repeatAudit.skippedChangedOrReplacedFiles, 0)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: owner)[26], 1)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(relative)), raw)
        XCTAssertFalse(fm.fileExists(atPath: pending.path))
    }

    func testOwnerConfirmedWrongOrMissingHistoricalMtimeHoldsOriginalArchive() throws {
        let fm = FileManager.default, root = try newRoot()
        defer { try? fm.removeItem(at: root) }
        let suite = "OwnerConfirmedHoldMtime-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (positive, raw, historic) = try ownerConfirmedPackage(root: root, label: "positive", defaults: defaults)
        let wrong = root.appendingPathComponent("wrong-mtime-archive")
        try fm.copyItem(at: positive, to: wrong)
        let relative = "captures/owner-confirmed.jsonl"
        try setSyntheticCaptureMtime(wrong.appendingPathComponent(relative),
            seconds: Int(beforeUnix) + 30, nanos: 987_654_321)
        let (_, wrongStamp) = try A.observeExactLocalCaptureStamp(documents: wrong, path: relative, expected: digest(raw))
        XCTAssertGreaterThan(abs(wrongStamp.modifiedUnix - historic), 0.001)
        let (missing, missingRaw, missingHistoric) = try ownerConfirmedPackage(
            root: root, label: "missing", defaults: defaults, missingHistoricalTime: true)
        XCTAssertEqual(missingHistoric, 0)
        for (label, archive, bytes) in [("wrong", wrong, raw), ("missing", missing, missingRaw)] {
            let target = try directory(root, label + "-target-support")
            let docs = try directory(root, label + "-target-documents")
            let originalManifest = try Data(contentsOf: archive.appendingPathComponent("manifest.json"))
            try StrapBackup.stage(try StrapBackup.validate(archive), support: target)
            let pending = target.appendingPathComponent("restore-pending-v1")
            XCTAssertFalse(fm.fileExists(atPath: pending.appendingPathComponent(RestoreCaptureActivationAdmission.receiptName).path))
            let pendingStamp = try A.observeExactLocalCaptureStamp(documents: pending, path: relative, expected: digest(bytes)).1
            let savedHistory = try fileIdentity(pending.appendingPathComponent("history.sqlite"))
            for _ in 0..<2 {
                XCTAssertThrowsError(try StrapBackup.activatePending(support: target, documents: docs, defaults: defaults)) {
                    XCTAssertTrue($0 is StrapBackup.RestoreHold)
                    XCTAssertTrue($0.localizedDescription.contains("Restore held"))
                }
                XCTAssertEqual(try A.observeExactLocalCaptureStamp(documents: pending, path: relative, expected: digest(bytes)).1, pendingStamp)
                XCTAssertEqual(try fileIdentity(pending.appendingPathComponent("history.sqlite")), savedHistory)
                XCTAssertEqual(try Data(contentsOf: pending.appendingPathComponent("manifest.json")), originalManifest)
                XCTAssertFalse(try fm.contentsOfDirectory(atPath: target.path).contains { $0.hasPrefix("restore-rejected-") })
            }
            XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(relative)), bytes)
            XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("strap-history-v18.sqlite").path))
            XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent(relative).path))
        }
        XCTAssertEqual(try Data(contentsOf: positive.appendingPathComponent(relative)), raw)
    }
}

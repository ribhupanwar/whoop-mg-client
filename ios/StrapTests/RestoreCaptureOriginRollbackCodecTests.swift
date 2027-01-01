import XCTest
import CryptoKit
@testable import Strap

/// Synthetic logical observations only. These tests exercise the codec and
/// its conservative classifications, not a native creation or unlink lease.
final class RestoreCaptureOriginRollbackCodecTests: XCTestCase {
    private typealias R = RestoreCaptureOriginRollbackCodec
    private typealias A = RestoreCaptureOriginReadOnlyAdmission
    private typealias P = RestoreCaptureOriginPlanner
    private let raw = A.Identity(bytes: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    private let owner = "SYNTHETIC-ORIGINAL-OWNER"
    private let path = "captures/fixture.jsonl"
    private let root = R.Node(device: 2, inode: 200)
    private let parent = R.Node(device: 2, inode: 201)
    private let token = UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!

    private func node(_ inode: UInt64) throws -> A.Node {
        let fields: [String: Any] = ["device": 1, "inode": inode]
        return try JSONDecoder().decode(A.Node.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    private func stamp(_ inode: UInt64, bytes: Int64) throws -> A.Stamp {
        let nodeFields: [String: Any] = ["device": 1, "inode": inode]
        let fields: [String: Any] = [
            "node": nodeFields, "bytes": bytes, "modifiedSeconds": 42, "modifiedNanos": 0,
            "changeSeconds": 43, "changeNanos": 0
        ]
        return try JSONDecoder().decode(A.Stamp.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    private func prior(_ name: String = "fixture.jsonl", full: Bool = false) -> P.PriorRow {
        .init(filename: name, source: owner, confidence: "explicit_runtime", fileSize: full ? raw.bytes : 0,
              modifiedUnix: 42, byteOffset: 0, status: "pending", lastError: nil,
              retainedBytes: full ? raw.bytes : 0, prefixBytes: full ? raw.bytes : 0,
              prefixSHA256: full ? raw.sha256 : nil, decodedOffset: 0, committedOffset: 0)
    }
    private var stable: P.StableFile { .init(identity: raw.planner, modifiedUnix: 42, closed: true) }
    private func advisory(paths: [String]? = nil, rows: [P.PriorRow], schema: P.Schema = .current,
                          clear: Bool = true, locals: [String: P.Local] = [:],
                          inert: [String: [P.InertReceipt]] = [:], later: Bool = false) throws -> A.Advisory {
        let names = paths ?? [path]
        let manifest = A.Identity(bytes: 100, sha256: String(repeating: later ? "b" : "a", count: 64))
        let history = A.Identity(bytes: 512, sha256: String(repeating: "c", count: 64))
        let stageMarker = A.Identity(bytes: 32, sha256: String(repeating: "d", count: 64))
        let preflight = A.Identity(bytes: 64, sha256: String(repeating: "e", count: 64))
        let expected = A.ExpectedStage(stageID: token, root: try node(10), manifest: manifest,
            stageMarker: stageMarker, preflightMarker: preflight, history: history)
        let census = P.Census(schema: schema, authorityJournalClear: clear, rows: rows)
        let files = names.map { P.InputFile(path: $0, manifest: raw.planner, verifiedPrivateCopy: stable) }
        let proposed = try P.plan(files: files, census: census, locals: locals,
                                  existingInert: inert, manifestSHA256: manifest.sha256)
        var stamps: [String: A.Stamp] = [
            "manifest.json": try stamp(11, bytes: manifest.bytes),
            "history.sqlite": try stamp(12, bytes: history.bytes),
            "restore-stage.json": try stamp(13, bytes: stageMarker.bytes),
            "restore-preflight.json": try stamp(14, bytes: preflight.bytes)
        ]
        for (index, name) in names.enumerated() { stamps[name] = try stamp(UInt64(20 + index), bytes: raw.bytes) }
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: later ? "2026-12-30T00:00:00Z" : "2026-12-25T00:00:00Z"))
        return .init(expectation: expected, capturedAt: date, captureRecords: Dictionary(uniqueKeysWithValues: names.map { ($0, raw) }),
                     sourceStamps: stamps, census: census, proposed: proposed)
    }
    private func fileStamp(_ inode: UInt64, bytes: Int64, modified: Int64 = 42, changed: Int64 = 43, links: Int64 = 1) -> R.Stamp {
        .init(node: .init(device: root.device, inode: inode), bytes: bytes,
              modifiedSeconds: modified, modifiedNanos: 0, changeSeconds: changed, changeNanos: 0, links: links)
    }
    private func observed(_ path: String, parent: R.Node, inode: UInt64,
                          identity: A.Identity? = nil, modified: Int64 = 42, changed: Int64 = 43,
                          links: Int64 = 1) -> R.FileObservation {
        let id = identity ?? raw
        return .init(path: path, root: root, parent: parent, identity: id,
                     stamp: fileStamp(inode, bytes: id.bytes, modified: modified, changed: changed, links: links))
    }
    private func baseline(_ item: P.Proposed, parent: R.Node? = nil, existing: R.FileObservation? = nil) -> R.Baseline {
        let p = parent ?? self.parent
        return .init(path: item.targetPath, root: root,
                     parentPath: item.targetPath.split(separator: "/").dropLast().joined(separator: "/"),
                     parent: p, kind: existing == nil ? .absent : .existing, existing: existing)
    }
    private func prepared(_ a: A.Advisory, baselines: [String: R.Baseline]? = nil,
                          retained: [String: R.SealedBytes] = [:]) throws -> R.PreparedIntent {
        let b: [String: R.Baseline]
        if let baselines {
            b = baselines
        } else {
            b = Dictionary(uniqueKeysWithValues: a.proposed.enumerated().map { i, item in
                (item.targetPath, baseline(item, parent: .init(device: root.device, inode: UInt64(201 + i))))
            })
        }
        return try R.prepareIntent(advisory: a, restoreToken: token, destinationRoot: root,
                                   baselines: b, retainedPrivateOrigins: retained)
    }
    private func copy(_ entry: R.Entry, inode: UInt64 = 300, published: Bool,
                      completedIdentity: A.Identity? = nil) throws -> R.CopyEvidence {
        let temp = try XCTUnwrap(entry.temporaryPath)
        let p = entry.baseline.parent
        let birth = R.Birth(path: temp, root: root, parent: p, openedEmpty: fileStamp(inode, bytes: 0, changed: 41))
        let full = observed(temp, parent: p, inode: inode, identity: completedIdentity, changed: 43)
        let final = published ? observed(entry.targetPath, parent: p, inode: inode, changed: 44) : nil
        return .init(entryID: entry.entryID, birth: birth, completed: full, published: final)
    }
    private func sealed(_ bytes: Data) -> R.SealedBytes {
        .init(bytes: bytes, expectedIdentity: .init(bytes: Int64(bytes.count),
            sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()))
    }
    private func object(_ bytes: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }
    private func data(_ obj: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    private func uncommitted(_ p: R.PreparedIntent) -> R.TransactionObservation {
        .verifiedUncommitted(token: token, intent: p.sealed.expectedIdentity)
    }
    private func absent(_ path: String, _ entry: R.Entry) -> R.Presence {
        .absent(path: path, root: root, parent: entry.baseline.parent)
    }
    private func status(_ p: R.PreparedIntent, book: R.SealedBytes?, transaction: R.TransactionObservation,
                        now: R.CurrentSlots?) throws -> R.RollbackStatus {
        let entry = try XCTUnwrap(p.intent.entries.first)
        return try XCTUnwrap(R.assessRollback(intent: p, copyBook: book, transaction: transaction,
            current: now.map { [entry.entryID: $0] } ?? [:]).first?.status)
    }

    func testIntentDeterministicQuarantineBindsOriginalPrivateProvenance() throws {
        let a = try advisory(rows: [prior()])
        let p = try prepared(a)
        let entry = try XCTUnwrap(p.intent.entries.first)
        let item = try XCTUnwrap(a.proposed.first)
        let origin = try XCTUnwrap(item.inertReceipts.first)
        XCTAssertEqual(p.intent.manifest, a.expectation.manifest)
        XCTAssertEqual(entry.sourcePath, path)
        XCTAssertEqual(entry.targetPath, P.inertPath(origin))
        XCTAssertEqual(entry.mode, .newCopy)
        XCTAssertTrue(entry.temporaryPath?.hasPrefix(entry.baseline.parentPath + "/.strap-restore-origin-v3-") == true)
        XCTAssertEqual(entry.origins.first?.originID, origin.originID)
        let privateRecord = try XCTUnwrap(p.privateOrigins[origin.originID])
        XCTAssertEqual(entry.origins.first?.privateRecord, privateRecord.expectedIdentity)
        let decoded = try object(privateRecord.bytes)
        XCTAssertEqual(decoded["authority"] as? String, "descriptive-only")
        XCTAssertEqual(decoded["originalManifestSHA256"] as? String, a.expectation.manifest.sha256)
        XCTAssertEqual(decoded["originalPath"] as? String, path)
        XCTAssertEqual((decoded["historical"] as? [String: Any])?["source"] as? String, owner)
        XCTAssertEqual((decoded["historical"] as? [String: Any])?["prefixBytes"] as? Int, 0)
        XCTAssertNil((decoded["historical"] as? [String: Any])?["prefixSHA256"])
        XCTAssertFalse(String(decoding: p.sealed.bytes, as: UTF8.self).contains(owner))
        XCTAssertEqual(try prepared(a).sealed, p.sealed)
        let verified = try R.validateIntent(p.sealed, against: a, restoreToken: token, destinationRoot: root, retainedPrivateOrigins: [:])
        XCTAssertEqual(verified.sealed, p.sealed)
        XCTAssertEqual(verified.privateOrigins, p.privateOrigins)
    }

    func testPredecessorAndAmbiguousBasenameEvidenceRemainDescriptive() throws {
        var old = prior()
        old.prefixBytes = nil; old.prefixSHA256 = nil; old.retainedBytes = nil
        old.decodedOffset = nil; old.committedOffset = nil
        let a = try advisory(rows: [old], schema: .predecessor(P.legacyColumns), clear: false)
        let p = try prepared(a)
        let origin = try XCTUnwrap(p.privateOrigins.values.first)
        let decoded = try object(origin.bytes)
        XCTAssertEqual(decoded["schema"] as? String, "predecessor")
        let historical = try XCTUnwrap(decoded["historical"] as? [String: Any])
        XCTAssertEqual(historical["source"] as? String, owner)
        XCTAssertNil(historical["prefixBytes"])
        XCTAssertNil(historical["prefixSHA256"])
        let columns = try XCTUnwrap(decoded["columns"] as? [String])
        XCTAssertFalse(columns.contains("prefix_bytes"))

        let aliases = try advisory(paths: [path, "captures/passive-live/fixture.jsonl"], rows: [prior()])
        let ambiguous = try prepared(aliases)
        XCTAssertEqual(ambiguous.privateOrigins.count, 2)
        for record in ambiguous.privateOrigins.values {
            let metadata = try object(record.bytes)
            XCTAssertEqual(metadata["association"] as? String, "ambiguous-basename")
            XCTAssertEqual(metadata["authority"] as? String, "descriptive-only")
        }
    }

    func testOriginalProvenanceDoesNotNormalizeCanonicallyEquivalentLabelsOrTimestampBits() throws {
        var row = prior()
        row.source = "SYNTHETIC-\u{00E9}"
        row.modifiedUnix = -0.0
        let a = try advisory(rows: [row])
        let item = try XCTUnwrap(a.proposed.first)
        let faithful = try prepared(a)
        let record = try XCTUnwrap(faithful.privateOrigins.values.first)
        let decoded = try object(record.bytes)
        let metadata = try XCTUnwrap(decoded["historical"] as? [String: Any])
        XCTAssertTrue((metadata["source"] as? String)?.utf8.elementsEqual(row.source!.utf8) == true)
        for mode in 0..<2 {
            var altered = row
            if mode == 0 { altered.source = "SYNTHETIC-e\u{0301}" }
            else { altered.modifiedUnix = 0.0 }
            // Swift's semantic equality would accept both substitutions.
            XCTAssertEqual(altered, row)
            let substituted = P.Proposed(sourcePath: item.sourcePath, targetPath: item.targetPath,
                disposition: item.disposition, historical: altered, inertReceipts: item.inertReceipts)
            let fabricated = A.Advisory(expectation: a.expectation, capturedAt: a.capturedAt,
                captureRecords: a.captureRecords, sourceStamps: a.sourceStamps, census: a.census, proposed: [substituted])
            XCTAssertThrowsError(try prepared(fabricated)) { XCTAssertEqual($0 as? R.Failure, .provenanceMismatch) }
        }
    }

    func testRetainedInertReusesExactPrivateLedgerSealAndOriginalDate() throws {
        let earlier = try advisory(rows: [prior()])
        let first = try prepared(earlier)
        let receipt = try XCTUnwrap(earlier.proposed.first?.inertReceipts.first)
        let inertPath = P.inertPath(receipt)
        let later = try advisory(paths: [inertPath], rows: [], schema: .absent, clear: false,
                                 inert: [inertPath: [receipt]], later: true)
        let second = try prepared(later, retained: first.privateOrigins)
        XCTAssertEqual(second.intent.entries.first?.targetPath, inertPath)
        XCTAssertEqual(second.privateOrigins, first.privateOrigins, "No new date or source metadata on re-restore")
        XCTAssertEqual(second.intent.entries.first?.origins, first.intent.entries.first?.origins)
        XCTAssertThrowsError(try prepared(later)) { XCTAssertEqual($0 as? R.Failure, .provenanceMismatch) }
        let original = try XCTUnwrap(first.privateOrigins[receipt.originID])
        var changed = try object(original.bytes)
        changed["authority"] = "source-proven"
        let forged = try sealed(data(changed))
        XCTAssertThrowsError(try prepared(later, retained: [receipt.originID: forged]))
        let altered = R.SealedBytes(bytes: try data(changed), expectedIdentity: original.expectedIdentity)
        XCTAssertThrowsError(try prepared(later, retained: [receipt.originID: altered]))
    }

    func testIntentSealAndBaselineCannotRebindOrInferAbsence() throws {
        let a = try advisory(rows: [prior()])
        let p = try prepared(a)
        let item = try XCTUnwrap(a.proposed.first)
        XCTAssertThrowsError(try prepared(a, baselines: [:]))
        let conflict = observed(item.targetPath, parent: parent, inode: 999,
            identity: .init(bytes: raw.bytes, sha256: String(repeating: "f", count: 64)))
        XCTAssertThrowsError(try prepared(a, baselines: [item.targetPath: baseline(item, existing: conflict)]))
        XCTAssertThrowsError(try R.validateIntent(p.sealed, against: a, restoreToken: UUID(), destinationRoot: root, retainedPrivateOrigins: [:]))
        let changedRoot = R.Node(device: 2, inode: 203)
        XCTAssertThrowsError(try R.validateIntent(p.sealed, against: a, restoreToken: token, destinationRoot: changedRoot, retainedPrivateOrigins: [:]))
        let json = try object(p.sealed.bytes)
        var wrong = json; wrong["version"] = 2
        XCTAssertThrowsError(try R.validateIntent(sealed(data(wrong)), against: a, restoreToken: token, destinationRoot: root, retainedPrivateOrigins: [:]))
        wrong = json; wrong["createdFiles"] = ["foreign"]
        XCTAssertThrowsError(try R.validateIntent(sealed(data(wrong)), against: a, restoreToken: token, destinationRoot: root, retainedPrivateOrigins: [:]))
        wrong = json
        var entries = try XCTUnwrap(wrong["entries"] as? [[String: Any]])
        entries[0]["targetPath"] = "captures/foreign.jsonl"; wrong["entries"] = entries
        XCTAssertThrowsError(try R.validateIntent(sealed(data(wrong)), against: a, restoreToken: token, destinationRoot: root, retainedPrivateOrigins: [:]))
    }

    func testTemporaryReceiptIsNotPublishedReceiptAndUnknownIsNeverCleanup() throws {
        let p = try prepared(advisory(rows: [prior()]))
        let entry = try XCTUnwrap(p.intent.entries.first), temp = try XCTUnwrap(entry.temporaryPath)
        let completed = try copy(entry, published: false)
        let book = try R.sealCopyBook([completed], intent: p)
        let exact = R.CurrentSlots(temporary: .file(completed.completed), target: absent(entry.targetPath, entry))
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p), now: exact), .reviewOwnedTemporary)
        XCTAssertEqual(try status(p, book: nil, transaction: uncommitted(p), now: exact), .holdUnreceipted)
        XCTAssertEqual(try status(p, book: book, transaction: .unavailable, now: exact), .holdTransactionUnknown)
        XCTAssertEqual(try status(p, book: book, transaction: .verifiedCommitted(token: token, intent: p.sealed.expectedIdentity), now: exact), .preserveCommitted)
        let renameWithoutReceipt = R.CurrentSlots(temporary: absent(temp, entry),
            target: .file(observed(entry.targetPath, parent: entry.baseline.parent, inode: completed.completed.stamp.node.inode, changed: 44)))
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p), now: renameWithoutReceipt), .holdObservationMismatch)
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p), now: nil), .holdObservationMismatch)
    }

    func testPublishedReceiptRequiresExactFreshInodeDigestParentAndAbsence() throws {
        let p = try prepared(advisory(rows: [prior()]))
        let entry = try XCTUnwrap(p.intent.entries.first), temp = try XCTUnwrap(entry.temporaryPath)
        let copy = try copy(entry, published: true)
        let published = try XCTUnwrap(copy.published)
        let book = try R.sealCopyBook([copy], intent: p)
        let absentTemp = absent(temp, entry)
        let valid = R.CurrentSlots(temporary: absentTemp, target: .file(published))
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p), now: valid), .reviewOwnedPublished)
        let changedInode = observed(entry.targetPath, parent: entry.baseline.parent, inode: 999, changed: 44)
        let changedStamp = observed(entry.targetPath, parent: entry.baseline.parent, inode: published.stamp.node.inode, changed: 99)
        let changedDigest = observed(entry.targetPath, parent: entry.baseline.parent, inode: published.stamp.node.inode,
            identity: .init(bytes: raw.bytes, sha256: String(repeating: "f", count: 64)), changed: 44)
        for changed in [changedInode, changedStamp, changedDigest] {
            XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p),
                now: .init(temporary: absentTemp, target: .file(changed))), .holdObservationMismatch)
        }
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p),
            now: .init(temporary: .file(copy.completed), target: .file(published))), .holdObservationMismatch)
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p),
            now: .init(temporary: .absent(path: temp, root: root, parent: .init(device: 2, inode: 999)),
                       target: .file(published))), .holdObservationMismatch)
        XCTAssertEqual(try status(p, book: book, transaction: uncommitted(p),
            now: .init(temporary: absentTemp, target: absent(entry.targetPath, entry))), .alreadyAbsent)
        XCTAssertEqual(try status(p, book: book,
            transaction: .verifiedUncommitted(token: UUID(), intent: p.sealed.expectedIdentity), now: valid), .holdTransactionUnknown)
    }

    func testExistingReuseNeverHasACopyReceiptOrRollbackCandidate() throws {
        let a = try advisory(rows: [prior()])
        let item = try XCTUnwrap(a.proposed.first)
        let existing = observed(item.targetPath, parent: parent, inode: 301)
        let p = try prepared(a, baselines: [item.targetPath: baseline(item, existing: existing)])
        let entry = try XCTUnwrap(p.intent.entries.first)
        XCTAssertEqual(entry.mode, .preserveExisting)
        XCTAssertNil(entry.temporaryPath)
        let empty = try R.sealCopyBook([], intent: p)
        XCTAssertEqual(try status(p, book: empty, transaction: uncommitted(p), now: nil), .preserveExisting)
        let forgedBirth = R.Birth(path: item.targetPath, root: root, parent: parent, openedEmpty: fileStamp(301, bytes: 0))
        let forged = R.CopyEvidence(entryID: entry.entryID, birth: forgedBirth, completed: existing, published: existing)
        XCTAssertThrowsError(try R.sealCopyBook([forged], intent: p))
    }

    func testPositiveCanonicalNewAndExistingDoNotBecomeQuarantineOrInventAbsence() throws {
        let empty = P.Local(file: .absent, owner: .absent, registry: .absent, aliases: .clear)
        let a = try advisory(rows: [prior(full: true)], locals: [path: empty])
        let p = try prepared(a), entry = try XCTUnwrap(p.intent.entries.first)
        XCTAssertEqual(entry.targetPath, path)
        XCTAssertEqual(entry.mode, .newCopy)
        XCTAssertTrue(entry.origins.isEmpty)
        XCTAssertTrue(p.privateOrigins.isEmpty)
        let existingLocal = P.Local(file: .observed(stable), owner: .absent, registry: .absent, aliases: .clear)
        let b = try advisory(rows: [prior(full: true)], locals: [path: existingLocal])
        let item = try XCTUnwrap(b.proposed.first)
        XCTAssertEqual(item.disposition, .eligibleExistingCanonical)
        XCTAssertThrowsError(try prepared(b), "Never infer an originally absent existing target")
        let exact = observed(item.targetPath, parent: parent, inode: 301)
        let retained = try prepared(b, baselines: [path: baseline(item, existing: exact)])
        XCTAssertEqual(retained.intent.entries.first?.mode, .preserveExisting)
        XCTAssertNil(retained.intent.entries.first?.temporaryPath)
        XCTAssertTrue(retained.privateOrigins.isEmpty)
    }

    func testDistinctTargetReceiptsCannotAliasPreservedOrOtherOwnedInode() throws {
        let other = "captures/second.jsonl"
        let a = try advisory(paths: [path, other], rows: [prior(), prior("second.jsonl")])
        let first = try XCTUnwrap(a.proposed.first), second = try XCTUnwrap(a.proposed.last)
        let p1 = R.Node(device: root.device, inode: 201), p2 = R.Node(device: root.device, inode: 202)
        let reused = observed(first.targetPath, parent: p1, inode: 500)
        let mixed = try prepared(a, baselines: [
            first.targetPath: baseline(first, parent: p1, existing: reused),
            second.targetPath: baseline(second, parent: p2)
        ])
        let new = try XCTUnwrap(mixed.intent.entries.first { $0.mode == .newCopy })
        XCTAssertThrowsError(try R.sealCopyBook([copy(new, inode: 500, published: true)], intent: mixed))
        XCTAssertThrowsError(try prepared(a, baselines: [
            first.targetPath: baseline(first, parent: p1),
            second.targetPath: baseline(second, parent: p1)
        ]), "Different parents cannot alias the same node")
        let allNew = try prepared(a, baselines: [
            first.targetPath: baseline(first, parent: p1), second.targetPath: baseline(second, parent: p2)
        ])
        let copies = try allNew.intent.entries.map { try copy($0, inode: 500, published: false) }
        XCTAssertThrowsError(try R.sealCopyBook(copies, intent: allNew))
    }

    func testExistingTargetOrBirthNeverAliasesStagedSourceInodeOnSameVolume() throws {
        let a = try advisory(rows: [prior()])
        let item = try XCTUnwrap(a.proposed.first)
        let sourceStamp = R.Stamp(try XCTUnwrap(a.sourceStamps[path]))
        let destination = R.Node(device: sourceStamp.node.device, inode: 800)
        let endParent = R.Node(device: sourceStamp.node.device, inode: 801)
        let parentPath = item.targetPath.split(separator: "/").dropLast().joined(separator: "/")
        let aliased = R.FileObservation(path: item.targetPath, root: destination, parent: endParent,
                                       identity: raw, stamp: sourceStamp)
        let existing = R.Baseline(path: item.targetPath, root: destination, parentPath: parentPath,
                                  parent: endParent, kind: .existing, existing: aliased)
        XCTAssertThrowsError(try R.prepareIntent(advisory: a, restoreToken: token, destinationRoot: destination,
            baselines: [item.targetPath: existing], retainedPrivateOrigins: [:]))
        let absent = R.Baseline(path: item.targetPath, root: destination, parentPath: parentPath,
                                parent: endParent, kind: .absent, existing: nil)
        let p = try R.prepareIntent(advisory: a, restoreToken: token, destinationRoot: destination,
            baselines: [item.targetPath: absent], retainedPrivateOrigins: [:])
        XCTAssertTrue(p.intent.forbiddenSourceNodes.contains(sourceStamp.node))
        let entry = try XCTUnwrap(p.intent.entries.first), temp = try XCTUnwrap(entry.temporaryPath)
        let empty = R.Stamp(node: sourceStamp.node, bytes: 0, modifiedSeconds: 42, modifiedNanos: 0,
                            changeSeconds: 43, changeNanos: 0, links: 1)
        let birth = R.Birth(path: temp, root: destination, parent: endParent, openedEmpty: empty)
        let completed = R.FileObservation(path: temp, root: destination, parent: endParent,
                                        identity: raw, stamp: sourceStamp)
        XCTAssertThrowsError(try R.sealCopyBook([.init(entryID: entry.entryID, birth: birth,
            completed: completed, published: nil)], intent: p))
    }

    func testCopyEvidenceRejectsDifferentOriginalDescriptorDigestAndUnknownBookFields() throws {
        let p = try prepared(advisory(rows: [prior()]))
        let entry = try XCTUnwrap(p.intent.entries.first)
        let valid = try copy(entry, published: true), temp = try XCTUnwrap(entry.temporaryPath)
        let wrongBirth = R.Birth(path: temp, root: root, parent: entry.baseline.parent, openedEmpty: fileStamp(999, bytes: 0))
        XCTAssertThrowsError(try R.sealCopyBook([.init(entryID: entry.entryID, birth: wrongBirth,
            completed: valid.completed, published: valid.published)], intent: p))
        let nonempty = R.Birth(path: temp, root: root, parent: entry.baseline.parent, openedEmpty: fileStamp(300, bytes: 1))
        XCTAssertThrowsError(try R.sealCopyBook([.init(entryID: entry.entryID, birth: nonempty,
            completed: valid.completed, published: valid.published)], intent: p))
        let wrongDigest = A.Identity(bytes: raw.bytes, sha256: String(repeating: "f", count: 64))
        XCTAssertThrowsError(try R.sealCopyBook([copy(entry, published: false, completedIdentity: wrongDigest)], intent: p))
        let wrongPublished = observed(entry.targetPath, parent: entry.baseline.parent, inode: 300, modified: 100, changed: 44)
        XCTAssertThrowsError(try R.sealCopyBook([.init(entryID: entry.entryID, birth: valid.birth,
            completed: valid.completed, published: wrongPublished)], intent: p))
        XCTAssertThrowsError(try R.sealCopyBook([valid, valid], intent: p))
        let book = try R.sealCopyBook([valid], intent: p)
        var changed = try object(book.bytes); changed["createdFiles"] = ["foreign"]
        XCTAssertThrowsError(try R.assessRollback(intent: p, copyBook: sealed(data(changed)), transaction: uncommitted(p), current: [:]))
        let altered = R.SealedBytes(bytes: try data(changed), expectedIdentity: book.expectedIdentity)
        XCTAssertThrowsError(try R.assessRollback(intent: p, copyBook: altered, transaction: uncommitted(p), current: [:]))
    }

    func testCancellationNeverReturnsClassification() throws {
        let a = try advisory(rows: [prior()])
        let p = try prepared(a), item = try XCTUnwrap(a.proposed.first)
        XCTAssertThrowsError(try R.prepareIntent(advisory: a, restoreToken: token, destinationRoot: root,
            baselines: [item.targetPath: baseline(item)], retainedPrivateOrigins: [:], cancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertThrowsError(try R.validateIntent(p.sealed, against: a, restoreToken: token, destinationRoot: root,
            retainedPrivateOrigins: [:], cancelled: { true })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertThrowsError(try R.assessRollback(intent: p, copyBook: nil, transaction: uncommitted(p), current: [:], cancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testFileOrBirthCannotAliasAnotherEntryDestinationEndParent() throws {
        let other = "captures/second.jsonl"
        let a = try advisory(paths: [path, other], rows: [prior(), prior("second.jsonl")])
        let first = try XCTUnwrap(a.proposed.first), second = try XCTUnwrap(a.proposed.last)
        let p1 = R.Node(device: root.device, inode: 201), p2 = R.Node(device: root.device, inode: 202)

        // The existing file is not its own parent, root, source, or another
        // preserved file. Its claimed inode is the OTHER end-parent.
        let contradictory = observed(first.targetPath, parent: p1, inode: p2.inode)
        XCTAssertThrowsError(try prepared(a, baselines: [
            first.targetPath: baseline(first, parent: p1, existing: contradictory),
            second.targetPath: baseline(second, parent: p2)
        ])) { XCTAssertEqual($0 as? R.Failure, .baselineMismatch) }
        let independent = observed(first.targetPath, parent: p1, inode: 500)
        XCTAssertNoThrow(try prepared(a, baselines: [
            first.targetPath: baseline(first, parent: p1, existing: independent),
            second.targetPath: baseline(second, parent: p2)
        ]))

        // Even before the other entry has a creation receipt, its directory
        // node cannot be the original writable descriptor of this file.
        let allNew = try prepared(a, baselines: [
            first.targetPath: baseline(first, parent: p1),
            second.targetPath: baseline(second, parent: p2)
        ])
        let entry = try XCTUnwrap(allNew.intent.entries.first { $0.targetPath == first.targetPath })
        XCTAssertThrowsError(try R.sealCopyBook([copy(entry, inode: p2.inode, published: false)], intent: allNew)) {
            XCTAssertEqual($0 as? R.Failure, .receiptMismatch)
        }
        XCTAssertNoThrow(try R.sealCopyBook([copy(entry, inode: 600, published: false)], intent: allNew))
    }

    func testFabricatedInvalidSourceRootCannotSealIntent() throws {
        let a = try advisory(rows: [prior()])
        let e = a.expectation
        let bad = A.ExpectedStage(stageID: e.stageID, root: try node(0), manifest: e.manifest,
                                  stageMarker: e.stageMarker, preflightMarker: e.preflightMarker, history: e.history)
        let fabricated = A.Advisory(expectation: bad, capturedAt: a.capturedAt,
            captureRecords: a.captureRecords, sourceStamps: a.sourceStamps, census: a.census, proposed: a.proposed)
        XCTAssertThrowsError(try prepared(fabricated)) { XCTAssertEqual($0 as? R.Failure, .intentMismatch) }
        XCTAssertNoThrow(try prepared(a))
    }

    func testFinalCancellationPollCannotReturnRollbackClassification() throws {
        let p = try prepared(advisory(rows: [prior()]))
        XCTAssertEqual(try status(p, book: nil, transaction: uncommitted(p), now: nil), .holdUnreceipted)
        // The no-copy-book path seals the exact intent once: one before
        // encode, one per 4096 bytes of JSON, one after bounded scanning,
        // one after hashing, then one per entry in each of the two loops.
        // Cancellation starts at the additional final observation.
        let jsonPolls = (p.sealed.bytes.count + 4095) / 4096
        let finalPoll = 4 + jsonPolls + 2 * p.intent.entries.count
        var polls = 0
        XCTAssertThrowsError(try R.assessRollback(intent: p, copyBook: nil, transaction: uncommitted(p),
            current: [:], cancelled: { polls += 1; return polls >= finalPoll })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(polls, finalPoll)
    }
}

import XCTest
import SQLite3
@testable import Strap

final class RestoreCaptureOriginPlannerTests: XCTestCase {
    private typealias P = RestoreCaptureOriginPlanner
    private let raw = P.Identity(bytes: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    private let owner = "SYNTHETIC-ORIGIN"
    private let path = "captures/fixture.jsonl"
    private var manifest: String { String(repeating: "a", count: 64) }

    private func prior(_ filename: String = "fixture.jsonl") -> P.PriorRow {
        .init(filename: filename, source: owner, confidence: "explicit_runtime", fileSize: raw.bytes,
              modifiedUnix: 42, byteOffset: 0, status: "pending", lastError: nil,
              retainedBytes: raw.bytes, prefixBytes: raw.bytes, prefixSHA256: raw.sha256,
              decodedOffset: 0, committedOffset: 0)
    }
    private func stable(_ identity: P.Identity? = nil, modified: Double = 42, closed: Bool = true) -> P.StableFile {
        .init(identity: identity ?? raw, modifiedUnix: modified, closed: closed)
    }
    private func file(_ path: String? = nil, copied: P.StableFile? = nil) -> P.InputFile {
        .init(path: path ?? self.path, manifest: raw, verifiedPrivateCopy: copied ?? stable())
    }
    private func local(_ state: P.LocalFile = .absent, _ row: P.LocalOwner = .absent,
                       _ registry: P.Registry = .absent, aliases: P.LocalAliases = .clear) -> P.Local {
        .init(file: state, owner: row, registry: registry, aliases: aliases)
    }
    private func doPlan(_ files: [P.InputFile], _ rows: [P.PriorRow], schema: P.Schema = .current,
                        clear: Bool = true, locals: [String: P.Local] = [:],
                        inert: [String: [P.InertReceipt]] = [:], manifest: String? = nil) throws -> [P.Proposed] {
        try P.plan(files: files, census: .init(schema: schema, authorityJournalClear: clear, rows: rows),
                   locals: locals, existingInert: inert, manifestSHA256: manifest ?? self.manifest)
    }
    private func assertQuarantine(_ result: [P.Proposed], _ reason: P.Reason,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(result.count, 1, file: file, line: line)
        XCTAssertEqual(result.first?.disposition, .quarantine(reason), file: file, line: line)
        XCTAssertEqual(result.first?.inertReceipts.count, 1, file: file, line: line)
        XCTAssertTrue(result.first?.targetPath.hasPrefix("captures/restore-unproven-v1/") == true, file: file, line: line)
    }

    func testOnlyExactPriorFullProofMakesCanonicalPlacementEligible() throws {
        let row = prior()
        let fresh = try doPlan([file()], [row], locals: [path: local()])
        XCTAssertEqual(fresh.first?.disposition, .eligibleNewCanonical)
        XCTAssertEqual(fresh.first?.targetPath, path)
        XCTAssertEqual(fresh.first?.historical, row)
        XCTAssertEqual(row.status, "pending", "Full-byte ownership is not replay completion")

        let retained = local(.observed(stable()), .observed(row, completeSchema: true, authorityJournalClear: true), .present(owner))
        XCTAssertEqual(try doPlan([file()], [row], locals: [path: retained]).first?.disposition, .eligibleExistingCanonical)
        var unowned = row
        unowned.source = nil; unowned.confidence = "unattributed"
        unowned.prefixBytes = 0; unowned.prefixSHA256 = nil
        let exactUnowned = local(.observed(stable()), .observed(unowned, completeSchema: true, authorityJournalClear: true))
        XCTAssertEqual(try doPlan([file()], [row], locals: [path: exactUnowned]).first?.disposition, .eligibleExistingCanonical)

        var confirmed = row
        confirmed.confidence = "owner_confirmed_same_band"
        XCTAssertEqual(try doPlan([file()], [confirmed], locals: [path: retained]).first?.disposition, .eligibleExistingCanonical)
        assertQuarantine(try doPlan([file(copied: stable(modified: 43))], [confirmed], locals: [path: local()]), .historicalProofMissing)
        assertQuarantine(try doPlan([file()], [confirmed], locals: [path: local(.observed(stable(modified: 43)))]), .localConflict)
    }

    func testMissingPartialMalformedAndPredecessorPriorRemainDescriptiveOnly() throws {
        let row = prior()
        var prefixless = row; prefixless.prefixBytes = 0; prefixless.prefixSHA256 = nil
        var partial = row; partial.prefixBytes = 1
        var malformed = row; malformed.prefixSHA256 = nil
        var emptyPair = prefixless; emptyPair.prefixSHA256 = ""
        var negative = row; negative.prefixBytes = -1
        var mismatch = row; mismatch.prefixSHA256 = String(repeating: "b", count: 64)
        var wrongSize = row; wrongSize.fileSize = 4
        var wrongOffset = row; wrongOffset.decodedOffset = 1; wrongOffset.committedOffset = 2
        var rejected = row; rejected.lastError = "Conflicting capture source registration rejected"
        var unattributed = row; unattributed.source = nil
        var confidence = row; confidence.confidence = "unreviewed"
        for candidate in [prefixless, partial, malformed, emptyPair, negative, mismatch, wrongSize, wrongOffset, rejected, unattributed, confidence] {
            let plan = try doPlan([file()], [candidate], locals: [path: local()])
            assertQuarantine(plan, .historicalProofMissing)
            XCTAssertEqual(plan.first?.historical, candidate)
        }
        assertQuarantine(try doPlan([file()], [], schema: .absent, clear: false, locals: [path: local()]), .historicalProofMissing)
        assertQuarantine(try doPlan([file()], [row], clear: false, locals: [path: local()]), .historicalProofMissing)
        // Same source row with missing predecessor columns cannot establish
        // current proof even if descriptive text and digest look complete.
        assertQuarantine(try doPlan([file()], [row], schema: .predecessor(P.legacyColumns), locals: [path: local()]), .historicalProofMissing)
    }

    func testUncertainSourceOrLocalEvidenceCannotAdmitCanonicalPath() throws {
        let row = prior()
        let missing = P.InputFile(path: path, manifest: raw, verifiedPrivateCopy: nil)
        XCTAssertThrowsError(try doPlan([missing], [row], locals: [path: local()]))
        XCTAssertThrowsError(try doPlan([file(copied: stable(closed: false))], [row], locals: [path: local()]))
        let changed = P.Identity(bytes: raw.bytes, sha256: String(repeating: "0", count: 64))
        XCTAssertThrowsError(try doPlan([file(copied: stable(changed))], [row], locals: [path: local()]))
        assertQuarantine(try doPlan([file()], [row]), .localEvidenceUnavailable)
        assertQuarantine(try doPlan([file()], [row], locals: [path: local(.unavailable)]), .localEvidenceUnavailable)
        assertQuarantine(try doPlan([file()], [row], locals: [path: local(.absent, .absent, .unavailable)]), .localEvidenceUnavailable)
        assertQuarantine(try doPlan([file()], [row], locals: [path: local(.absent, .absent, .present("FOREIGN"))]), .localConflict)
        assertQuarantine(try doPlan([file()], [row], locals: [path: local(.observed(stable(changed)))]), .localConflict)
        assertQuarantine(try doPlan([file()], [row], locals: [path: local(aliases: .conflicting)]), .localConflict)
        assertQuarantine(try doPlan([file()], [row], locals: [path: local(aliases: .unavailable)]), .localEvidenceUnavailable)
        var other = row; other.source = "FOREIGN"
        let conflicting = local(.observed(stable()), .observed(other, completeSchema: true, authorityJournalClear: true))
        assertQuarantine(try doPlan([file()], [row], locals: [path: conflicting]), .localConflict)
        let stale = local(.absent, .observed(row, completeSchema: true, authorityJournalClear: true))
        assertQuarantine(try doPlan([file()], [row], locals: [path: stale]), .localConflict)
        let unverifiedOwner = local(.observed(stable()), .unavailable)
        assertQuarantine(try doPlan([file()], [row], locals: [path: unverifiedOwner]), .localConflict)
    }

    func testDuplicateBasenamesAndPathAliasesNeverBecomeCanonical() throws {
        let aliases = [path, "captures/passive-live/fixture.jsonl", "captures/aptures/fixture.jsonl",
                       "captures/aptures/passive-live/fixture.jsonl"]
        let inputs = aliases.map { file($0) }
        let locals = Dictionary(uniqueKeysWithValues: aliases.map { ($0, local()) })
        let result = try doPlan(inputs, [prior()], locals: locals)
        XCTAssertEqual(result.count, 4)
        XCTAssertTrue(result.allSatisfy { $0.disposition == .quarantine(.basenameAlias) })
        XCTAssertEqual(Set(result.map(\.targetPath)).count, 4)
        XCTAssertEqual(try doPlan(Array(inputs.reversed()), [prior()], locals: locals), result)
        assertQuarantine(try doPlan([file()], [prior(), prior("FIXTURE.JSONL")], locals: [path: local()]), .basenameAlias)
        XCTAssertThrowsError(try doPlan([file(), file("captures/FIXTURE.jsonl")], [prior()]))
        XCTAssertThrowsError(try doPlan([file("captures/Passive-Live/fixture.jsonl")], [prior()]))
        XCTAssertThrowsError(try doPlan([file("captures/../fixture.jsonl")], [prior()]))
        XCTAssertThrowsError(try doPlan([file("captures/é.jsonl")], [prior()]))
        assertQuarantine(try doPlan([file("captures/fixture.JSONL")], [prior("fixture.JSONL")]), .historicalProofMissing)
        XCTAssertEqual(try doPlan([file("captures/other-nested/fixture.jsonl")], [prior()]).first?.disposition, .unrelated)
    }

    func testDeterministicRawIdentityAndReRestoreMultipleDescriptiveOriginReceipts() throws {
        let a = try P.inertReceipt(path: path, identity: raw, originalManifestSHA256: manifest)
        XCTAssertEqual(a.fileID, "dddaea3e5826a1cd7113133fd1074d1cc56d94bb2a25926fb36357826303ac8f")
        XCTAssertEqual(a.originID, "8c01128c58f4cf87594150b95b006cc5211fd38c8aa5b1bd5da97fadb6255df1")
        let b = try P.inertReceipt(path: path, identity: raw, originalManifestSHA256: String(repeating: "b", count: 64))
        XCTAssertEqual(a.fileID, b.fileID)
        XCTAssertNotEqual(a.originID, b.originID)
        XCTAssertNotEqual(a.fileID, try P.inertReceipt(path: "captures/passive-live/fixture.jsonl", identity: raw, originalManifestSHA256: manifest).fileID)
        let inertPath = P.inertPath(a)
        let plan = try doPlan([file(inertPath)], [], schema: .absent, clear: false, inert: [inertPath: [a,b]])
        XCTAssertEqual(plan.first?.targetPath, inertPath)
        XCTAssertEqual(plan.first?.disposition, .retainInert)
        XCTAssertEqual(plan.first?.inertReceipts, [a,b].sorted { $0.originID < $1.originID })
        XCTAssertThrowsError(try doPlan([file(inertPath)], [], inert: [:]))
        XCTAssertThrowsError(try doPlan([], [], inert: [inertPath: [a]]))
        XCTAssertThrowsError(try doPlan([file(inertPath)], [], inert: [inertPath: [a,a]]))
        // Collision of already-inert and incoming canonical bytes must not
        // be interpreted as permission to overwrite either record.
        XCTAssertThrowsError(try doPlan([file(inertPath), file()], [], inert: [inertPath: [a]]))
    }

    func testAggregateBudgetChargesLocalObservationsEvenWhenTheyWillNotBeUsed() throws {
        var budget = P.InputBudget()
        try budget.records(P.maxInputRecords - 1)
        try budget.records()
        XCTAssertThrowsError(try budget.records()) { XCTAssertEqual($0 as? P.Failure, .capacity) }
        XCTAssertThrowsError(try budget.records(-1)) { XCTAssertEqual($0 as? P.Failure, .capacity) }

        let block = String(repeating: "a", count: 4096)
        for _ in 0..<(P.maxTextBytes / block.utf8.count) { try budget.text(block) }
        XCTAssertThrowsError(try budget.text("x")) { XCTAssertEqual($0 as? P.Failure, .capacity) }

        // Each local row is individually bounded and its raw file is a real
        // replay-visible input. There is no prior owner, so the old planner
        // could ignore every local row. The aggregate must still be charged.
        let count = P.maxTextBytes / block.utf8.count + 1
        var inputs = [P.InputFile]()
        var observations = [String: P.Local]()
        for index in 0..<count {
            let name = "local-\(index).jsonl"
            let path = "captures/" + name
            var row = prior(name)
            row.lastError = block
            inputs.append(file(path))
            observations[path] = local(.absent, .observed(row, completeSchema: true, authorityJournalClear: true))
        }
        let one = try XCTUnwrap(inputs.first)
        assertQuarantine(try doPlan([one], [], schema: .absent, clear: false,
                                    locals: [one.path: try XCTUnwrap(observations[one.path])]), .historicalProofMissing)
        XCTAssertThrowsError(try doPlan(inputs, [], schema: .absent, clear: false, locals: observations)) {
            XCTAssertEqual($0 as? P.Failure, .capacity)
        }

        XCTAssertThrowsError(try doPlan([file()], [prior()], locals: ["captures/unlisted.jsonl": local()])) {
            XCTAssertEqual($0 as? P.Failure, .malformedInventory)
        }
        let unrelated = "captures/other-nested/fixture.jsonl"
        XCTAssertThrowsError(try doPlan([file(unrelated)], [], locals: [unrelated: local()])) {
            XCTAssertEqual($0 as? P.Failure, .malformedInventory)
        }
    }

    func testAggregateBudgetChargesEveryInertReceiptBeforeRebinding() throws {
        let longPath = "captures/passive-live/" + String(repeating: "x", count: 249) + ".jsonl"
        let receipt = try P.inertReceipt(path: longPath, identity: raw, originalManifestSHA256: manifest)
        let inertPath = P.inertPath(receipt)
        let logicalBytes = receipt.originalPath.utf8.count + receipt.originalManifestSHA256.utf8.count
            + receipt.raw.sha256.utf8.count + receipt.fileID.utf8.count + receipt.originID.utf8.count
        let count = P.maxTextBytes / logicalBytes + 1
        XCTAssertLessThan(count, P.maxFiles)
        // Repeated values deliberately share storage but still represent
        // separate logical observations. Capacity rejection comes first;
        // no large rebinding/hash pass or successful duplicate receipt.
        let receipts = Array(repeating: receipt, count: count)
        let valid = try doPlan([file(inertPath)], [], inert: [inertPath: [receipt]])
        XCTAssertEqual(valid.first?.disposition, .retainInert)
        XCTAssertThrowsError(try doPlan([file(inertPath)], [], inert: [inertPath: receipts])) {
            XCTAssertEqual($0 as? P.Failure, .capacity)
        }
        XCTAssertThrowsError(try doPlan([file(inertPath)], [], inert: [inertPath: []])) {
            XCTAssertEqual($0 as? P.Failure, .missingInertReceipt)
        }
    }

    func testParentFileConflictsAreRejectedOnInputsAndProposedTargets() throws {
        for nested in ["captures/fixture.jsonl/child.jsonl", "captures/FIXTURE.JSONL/deeper/child.jsonl"] {
            XCTAssertThrowsError(try doPlan([file(), file(nested)], [prior()])) {
                XCTAssertEqual($0 as? P.Failure, .ambiguousPath)
            }
        }
        let parent = "captures/other-nested/parent.jsonl"
        let child = "captures/other-nested/parent.jsonl/child.jsonl"
        XCTAssertThrowsError(try doPlan([file(parent), file(child)], [])) {
            XCTAssertEqual($0 as? P.Failure, .ambiguousPath)
        }
        // The same pure file/path predicate is applied to final targets, even
        // if a future disposition transformation produces a new conflict.
        XCTAssertThrowsError(try P.rejectParentFileConflicts(Set([
            "captures/restore-unproven-v1/target", "captures/restore-unproven-v1/target/capture.jsonl"
        ]))) { XCTAssertEqual($0 as? P.Failure, .ambiguousPath) }
        XCTAssertNoThrow(try P.rejectParentFileConflicts(Set([
            "captures/fixture.jsonl", "captures/passive-live/fixture.jsonl",
            "captures/fixture.jsonl-other/child.jsonl"
        ])))
    }

    private func updatePrivate(_ url: URL, _ sql: String) throws {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let db = connection else {
            if let connection { sqlite3_close(connection) }
            throw P.Failure.malformedInventory
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw P.Failure.malformedInventory }
    }

    func testActualBoundedStandaloneCensusRetainsKnownPredecessorClaimsWithoutAuthority() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("private.sqlite")
        do {
            let database = try HistoryDatabase(url: archive)
            try database.checkpointCaptureFileMetadata(filename: "fixture.jsonl", source: owner,
                fileSize: raw.bytes, modifiedUnix: 42, prefixBytes: raw.bytes,
                prefixSha256: raw.sha256, status: "pending", priorPrefixVerified: true)
        }
        try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(archive)
        let original = try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive)
        XCTAssertEqual(original.schema, .current)
        XCTAssertTrue(original.authorityJournalClear)
        XCTAssertEqual(original.rows, [prior()])
        XCTAssertEqual(try doPlan([file()], original.rows, schema: original.schema,
                                  clear: original.authorityJournalClear, locals: [path: local()]).first?.disposition,
                       .eligibleNewCanonical)

        try updatePrivate(archive, "INSERT INTO history_meta(key,value) VALUES('backup-capture-metadata:synthetic','unresolved')")
        let blocked = try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive)
        XCTAssertFalse(blocked.authorityJournalClear)
        XCTAssertEqual(blocked.rows, original.rows)
        assertQuarantine(try doPlan([file()], blocked.rows, clear: blocked.authorityJournalClear, locals: [path: local()]), .historicalProofMissing)
        try updatePrivate(archive, "DELETE FROM history_meta WHERE key='backup-capture-metadata:synthetic'")

        for column in ["retained_bytes", "prefix_bytes", "prefix_sha256", "decoded_offset", "committed_offset", "anchor_checked_revision_count"] {
            try updatePrivate(archive, "ALTER TABLE capture_inventory DROP COLUMN " + column)
        }
        try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(archive)
        let predecessor = try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive)
        XCTAssertEqual(predecessor.schema, .predecessor(P.legacyColumns))
        XCTAssertFalse(predecessor.authorityJournalClear)
        let old = try XCTUnwrap(predecessor.rows.first)
        XCTAssertEqual(old.filename, "fixture.jsonl")
        XCTAssertEqual(old.source, owner)
        XCTAssertEqual(old.confidence, "explicit_runtime")
        XCTAssertNil(old.prefixBytes)
        XCTAssertNil(old.prefixSHA256)
        XCTAssertEqual(old.fileSize, raw.bytes)
        assertQuarantine(try doPlan([file()], predecessor.rows, schema: predecessor.schema,
                                    clear: predecessor.authorityJournalClear, locals: [path: local()]), .historicalProofMissing)
        try updatePrivate(archive, "UPDATE capture_inventory SET source=X'0102'")
        XCTAssertThrowsError(try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive))
        try updatePrivate(archive, "UPDATE capture_inventory SET source=CAST(X'FF' AS TEXT)")
        XCTAssertThrowsError(try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive))
        try updatePrivate(archive, "UPDATE capture_inventory SET source='OWNER'")
        try updatePrivate(archive, "ALTER TABLE capture_inventory DROP COLUMN source_confidence")
        XCTAssertThrowsError(try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive))
        try updatePrivate(archive, "DROP TABLE capture_inventory")
        let absent = try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive)
        XCTAssertEqual(absent.schema, .absent)
        XCTAssertTrue(absent.rows.isEmpty)
        try updatePrivate(archive, "CREATE VIEW capture_inventory AS SELECT 'fake' AS filename")
        XCTAssertThrowsError(try HistoryDatabase.readRestoreCaptureOriginCensus(privateArchive: archive))
    }
}

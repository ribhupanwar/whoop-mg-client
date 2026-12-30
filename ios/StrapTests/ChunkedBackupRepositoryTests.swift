import Foundation
import SQLite3
import XCTest
@testable import Strap

final class ChunkedBackupRepositoryTests: XCTestCase {
    private var base: URL!
    private var source: URL!
    private var repository: ChunkedBackupRepository!
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("chunks-" + UUID().uuidString)
        source = base.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        repository = ChunkedBackupRepository(root: base.appendingPathComponent("repository"))
        repository.reserveBytes = 0
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func bytes(_ count: Int, seed: UInt64) -> Data {
        var state = seed &* 0x9E3779B97F4A7C15 &+ 1
        var output = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            output[i] = UInt8(truncatingIfNeeded: state)
        }
        return Data(output)
    }
    private func put(_ name: String, _ data: Data) throws {
        try data.write(to: source.appendingPathComponent(name))
    }
    private func commit(_ names: [String], at time: TimeInterval = 0) throws
        -> (snapshot: ChunkedBackupRepository.Snapshot, statistics: ChunkedBackupRepository.Statistics) {
        try repository.commit(folder: source,
                              files: names.map { .init(path: $0, expectedSHA256: nil) },
                              now: Date(timeIntervalSince1970: 1_000_000 + time))
    }
    private func restored(_ id: String, _ name: String) throws -> Data {
        let out = base.appendingPathComponent("out-" + UUID().uuidString)
        try repository.materialize(id, to: out)
        return try Data(contentsOf: out.appendingPathComponent(name))
    }
    private func chunkFiles() -> [URL] {
        let all = FileManager.default.enumerator(at: repository.root.appendingPathComponent("chunks"),
                                                 includingPropertiesForKeys: nil)
        return (all?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent.count == 64 }
    }

    private let priorCaptureName = "capture-20261225-010203-00000000-1111-2222-3333-444444444444.jsonl"

    private func selectedPriorFixture(prefixless: Bool = false, issueSQL: String? = nil)
        throws -> (DailyLocalBackup.VerifiedReceipt,Int64,Data,ChunkedBackupRepository.Snapshot) {
        let fm=FileManager.default
        let captures=source.appendingPathComponent("captures",isDirectory:true)
        try fm.createDirectory(at:captures,withIntermediateDirectories:true)
        let capture=bytes(ChunkedBackupRepository.chunkSize*2+37,seed:91)
        let relative="captures/"+priorCaptureName
        try capture.write(to:source.appendingPathComponent(relative))
        try bytes(ChunkedBackupRepository.chunkSize*4+15,seed:92).write(to:captures.appendingPathComponent("unrelated.jsonl"))
        try Data("synthetic preferences".utf8).write(to:source.appendingPathComponent("persisted-records.plist"))
        let history=source.appendingPathComponent("history.sqlite")
        if fm.fileExists(atPath:history.path) { try fm.removeItem(at:history) }
        // Actual production schema, private synthetic file. No live history.
        do { _=try HistoryDatabase(url:history) }
        var handle: OpaquePointer?
        let opened=sqlite3_open_v2(history.path,&handle,SQLITE_OPEN_READWRITE,nil)
        guard opened==SQLITE_OK,let handle else {
            sqlite3_close(handle)
            XCTFail("Cannot open synthetic prior history")
            throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
        }
        let digest=PersistenceDiagnostics.digest(capture)
        let prefix=prefixless ? "0,NULL" : "\(capture.count),'\(digest)'"
        let sql="""
            PRAGMA journal_mode=DELETE;
            INSERT INTO capture_inventory(filename,source,source_confidence,file_size,modified_unix,byte_offset,
              v18_complete,revision_complete,status,retained_bytes,prefix_bytes,prefix_sha256,decoded_offset,committed_offset)
            VALUES('\(priorCaptureName)','synthetic-owner','explicit_runtime',\(capture.count),1.25,\(capture.count),
              1,1,'completed',\(capture.count),\(prefix),\(capture.count),\(capture.count));
            """
        let rc=sqlite3_exec(handle,sql,nil,nil,nil)
        let issueRC=issueSQL.map{sqlite3_exec(handle,$0,nil,nil,nil)} ?? SQLITE_OK
        let closed=sqlite3_close(handle)
        XCTAssertEqual(rc,SQLITE_OK)
        XCTAssertEqual(issueRC,SQLITE_OK)
        XCTAssertEqual(closed,SQLITE_OK)
        guard rc==SQLITE_OK,issueRC==SQLITE_OK,closed==SQLITE_OK else {throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable}
        let names=["history.sqlite",relative,"captures/unrelated.jsonl","persisted-records.plist"]
        let records=try names.map {try PersistenceDiagnostics.fileRecord(source.appendingPathComponent($0),relativePath:$0)}
        let date=Date(timeIntervalSince1970:1_700_000_000)
        let summary=try PersistenceDiagnostics.inspectSnapshot(history)
        let manifest=PersistenceDiagnostics.Manifest(formatVersion:1,purpose:"strap-backup",createdAt:date,
            bundleIdentifier:"synthetic.test",build:"fixture",algorithmVersion:1,database:summary,files:records,
            persistedRecords:[],missing:[],note:"synthetic selected proof fixture",deviceIdentity:nil)
        let encoder=JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to:source.appendingPathComponent("manifest.json"))
        let snap=try repository.commit(folder:source,files:(names+["manifest.json"]).map {
            .init(path:$0,expectedSHA256:nil)
        },now:date).snapshot
        let identity=try repository.verifyAndIdentify(snap.id)
        let receipt=DailyLocalBackup.VerifiedReceipt(version:1,identity:identity,innerCreatedAt:date,
            verifiedAt:date.addingTimeInterval(1))
        return (receipt,Int64(records.first(where:{$0.path=="history.sqlite"})!.bytes),capture,snap)
    }

    func testPriorSelectedEvidenceStagesOnlyDatabaseAndDoesNotClaimFullAvailability() throws {
        let (receipt,dbBytes,capture,snapshot)=try selectedPriorFixture()
        let target=base.appendingPathComponent("selected-proof")
        repository.availableBytes={_ in dbBytes}
        XCTAssertGreaterThan(snapshot.files.reduce(0){$0+$1.bytes},dbBytes)
        let proof=try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,scratchDestination:target)
        XCTAssertEqual(proof.stagedDatabaseBytes,dbBytes)
        XCTAssertEqual(proof.rawBytes,Int64(capture.count))
        XCTAssertEqual(proof.rawSHA256,PersistenceDiagnostics.digest(capture))
        XCTAssertEqual(proof.archived.prefixBytes,Int64(capture.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt.identity,to:target))
        // Unrelated raw is deliberately not part of selected prior proof.
        let chunk=snapshot.files.first(where:{$0.path=="captures/unrelated.jsonl"})!.chunks.first!
        try FileManager.default.removeItem(at:repository.root.appendingPathComponent("chunks/"+String(chunk.prefix(2))+"/"+chunk))
        XCTAssertThrowsError(try repository.verify(snapshot.id))
        XCTAssertEqual(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,scratchDestination:target).rawSHA256,proof.rawSHA256)
        XCTAssertEqual(try repository.identityStatus(receipt.identity),.matches)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
    }

    func testPriorSelectedEvidenceRejectsMissingArchivedPrefixAndMalformedJournalWithoutPublishing() throws {
        let target=base.appendingPathComponent("selected-proof")
        let (missing,_,_,_)=try selectedPriorFixture(prefixless:true)
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(missing,captureName:priorCaptureName,scratchDestination:target)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.PriorCaptureEvidenceFailure,.unavailable)
            XCTAssertFalse($0.localizedDescription.contains(self.priorCaptureName))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
        let (issue,_,_,_)=try selectedPriorFixture(issueSQL:"INSERT INTO history_meta(key,value) VALUES(CAST('backup-capture-metadata-v1:synthetic' AS BLOB),'{}')")
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(issue,captureName:priorCaptureName,scratchDestination:target))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
        let (valid,dbBytes,_,_)=try selectedPriorFixture()
        var polls=0
        repository.availableBytes={_ in polls += 1;return polls==1 ? dbBytes:0}
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(valid,captureName:priorCaptureName,scratchDestination:target)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.PriorCaptureEvidenceFailure,.insufficientSpace)
        }
        XCTAssertGreaterThanOrEqual(polls,2)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
    }

    func testPriorSelectedEvidenceAuthenticatesSealedSnapshotOnlyWithExactKey() throws {
        repository.keys=try BackupKeys(master:bytes(32,seed:93))
        let exact=repository.keys
        let (receipt,dbBytes,capture,_)=try selectedPriorFixture()
        XCTAssertEqual(receipt.identity.version,2)
        let target=base.appendingPathComponent("sealed-selected")
        repository.availableBytes={_ in dbBytes}
        XCTAssertEqual(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,scratchDestination:target).rawSHA256,PersistenceDiagnostics.digest(capture))
        repository.keys=nil
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,scratchDestination:target))
        repository.keys=try BackupKeys(master:bytes(32,seed:94))
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,scratchDestination:target))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
        repository.keys=exact
        XCTAssertEqual(try repository.identityStatus(receipt.identity),.matches)
    }

    func testPriorSelectedEvidenceWrapperRequiresExactRecordedLocalReceipt() async throws {
        let support=base.appendingPathComponent("support",isDirectory:true)
        repository=ChunkedBackupRepository(root:support.appendingPathComponent("daily-backups/repository",isDirectory:true))
        repository.reserveBytes=0
        let (receipt,_,capture,_)=try selectedPriorFixture()
        let suite="selected-evidence-"+UUID().uuidString
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let actor=DailyLocalBackup()
        let store=InMemoryBackupKeyStore()
        do {
            _=try await actor.inspectRecordedPriorCaptureEvidence(filename:priorCaptureName,supportDirectory:support,
                defaults:defaults,keyStore:store)
            XCTFail("No receipt cannot prove prior evidence")
        } catch { XCTAssertEqual(error as? ChunkedBackupRepository.PriorCaptureEvidenceFailure,.unavailable) }
        try DailyLocalBackup.recordVerified(.init(identity:receipt.identity,innerCreatedAt:receipt.innerCreatedAt),
            defaults:defaults,verifiedAt:receipt.verifiedAt)
        let bytesBefore=defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey)
        let proof=try await actor.inspectRecordedPriorCaptureEvidence(filename:priorCaptureName,expectedReceipt:receipt,
            supportDirectory:support,defaults:defaults,keyStore:store)
        XCTAssertEqual(proof.rawSHA256,PersistenceDiagnostics.digest(capture))
        XCTAssertEqual(defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey),bytesBefore)
        XCTAssertNil(store.key)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:support.path),["daily-backups"])
    }

    func testRecoveryPreviewManifestReobservationDoesNotTrustUnchangedReceipt() async throws {
        let support = base.appendingPathComponent("support", isDirectory: true)
        repository = ChunkedBackupRepository(root: support.appendingPathComponent("daily-backups/repository", isDirectory: true))
        repository.reserveBytes = 0
        let (receipt, _, _, snapshot) = try selectedPriorFixture()
        let suite = "preview-reobservation-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let actor = DailyLocalBackup()
        let store = InMemoryBackupKeyStore()
        try DailyLocalBackup.recordVerified(.init(identity: receipt.identity, innerCreatedAt: receipt.innerCreatedAt),
            defaults: defaults, verifiedAt: receipt.verifiedAt)
        let receiptBefore = try XCTUnwrap(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey))
        let manifest = repository.root.appendingPathComponent("snapshots/" + snapshot.id + ".json")
        let manifestBefore = try Data(contentsOf: manifest)
        let cancellation = ChunkedBackupRepository.ReceiptProofCancellation()
        try await actor.requireRecordedPriorEvidenceManifest(receipt, supportDirectory: support,
            isolatedDefaultsSuite: suite, keyStore: store, cancellation: cancellation)

        try FileManager.default.removeItem(at: manifest)
        do {
            try await actor.requireRecordedPriorEvidenceManifest(receipt, supportDirectory: support,
                isolatedDefaultsSuite: suite, keyStore: store, cancellation: cancellation)
            XCTFail("An unchanged receipt must not admit a deleted manifest")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifest.path))
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), receiptBefore)

        let substituted = Data(repeating: 0x41, count: manifestBefore.count)
        try substituted.write(to: manifest)
        do {
            try await actor.requireRecordedPriorEvidenceManifest(receipt, supportDirectory: support,
                isolatedDefaultsSuite: suite, keyStore: store, cancellation: cancellation)
            XCTFail("An unchanged receipt must not admit substituted manifest bytes")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: manifest), substituted)

        try manifestBefore.write(to: manifest)
        try await actor.requireRecordedPriorEvidenceManifest(receipt, supportDirectory: support,
            isolatedDefaultsSuite: suite, keyStore: store, cancellation: cancellation)
        cancellation.cancel()
        do {
            try await actor.requireRecordedPriorEvidenceManifest(receipt, supportDirectory: support,
                isolatedDefaultsSuite: suite, keyStore: store, cancellation: cancellation)
            XCTFail("A cancelled preview must not report a manifest match")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: manifest), manifestBefore)
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), receiptBefore)
        XCTAssertNil(store.key)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["daily-backups"])
    }

    func testRecoveryPreviewSelectsOnlyIncompleteCheckpointAndDoesNotChangeIt() throws {
        _ = try selectedPriorFixture(prefixless: true)
        // This is the test's own synthetic, fully-created database, not the
        // process's live archive or persistent capture authority.
        let history = source.appendingPathComponent("history.sqlite")
        do {
            let database = try HistoryDatabase(url: history, readOnly: true)
            let before = try XCTUnwrap(database.captureInventoryEntry(filename: priorCaptureName))
            let cancellation = BackupRecoveryReadCancellation()
            XCTAssertEqual(try database.firstBackupRecoveryCandidate(cancellation: cancellation), priorCaptureName)
            let observation = try database.observeBackupRecoveryCurrentRow(filename: priorCaptureName, cancellation: cancellation)
            XCTAssertEqual(observation.row, before)
            XCTAssertEqual(try database.captureInventoryEntry(filename: priorCaptureName), before)
            cancellation.cancel()
            XCTAssertThrowsError(try database.firstBackupRecoveryCandidate(cancellation: cancellation)) {
                XCTAssertEqual($0 as? BackupRecoveryReadHold, .cancelled)
            }
        }
        _ = try selectedPriorFixture()
        do {
            let database = try HistoryDatabase(url: history, readOnly: true)
            let before = try XCTUnwrap(database.captureInventoryEntry(filename: priorCaptureName))
            XCTAssertNil(try database.firstBackupRecoveryCandidate(cancellation: BackupRecoveryReadCancellation()))
            XCTAssertEqual(try database.captureInventoryEntry(filename: priorCaptureName), before)
        }
    }

    func testRoundTripIncludingEmptyAndBoundarySizes() throws {
        let size = ChunkedBackupRepository.chunkSize
        let cases = ["empty": Data(), "exact": bytes(size, seed: 1), "over": bytes(size * 2 + 7, seed: 2),
                     "zeros": Data(count: size * 3)]
        for (name, data) in cases { try put(name, data) }
        let first = try commit(Array(cases.keys))
        try repository.verify(first.snapshot.id)
        for (name, data) in cases { XCTAssertEqual(try restored(first.snapshot.id, name), data, name) }
    }

    func testPriorReceiptMaterializationBindsExactDecodedManifestNotOnlyID() throws {
        let original = bytes(ChunkedBackupRepository.chunkSize + 17, seed: 61)
        let replacement = bytes(ChunkedBackupRepository.chunkSize + 17, seed: 62)
        try put("capture", original)
        let prior = try commit(["capture"]).snapshot
        let receipt = try repository.verifyAndIdentify(prior.id)
        let manifestURL = repository.root.appendingPathComponent("snapshots/" + prior.id + ".json")
        let originalManifest = try Data(contentsOf: manifestURL)
        try put("capture", replacement)
        let other = try commit(["capture"], at: day).snapshot
        let substitute = try JSONEncoder().encode(ChunkedBackupRepository.Snapshot(version: prior.version,
            id: prior.id, createdAt: prior.createdAt, files: other.files))
        let first = base.appendingPathComponent("receipt-copy")
        try repository.materializeVerifiedReceipt(receipt, to: first)
        XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("capture")), original)
        XCTAssertEqual(try repository.identityStatus(receipt), .matches)
        // Controlled alternate same-ID manifest, switched back AFTER decode
        // if an ID-only implementation reaches its staging admission callback.
        var admitted = false
        try substitute.write(to: manifestURL, options: .atomic)
        repository.availableBytes = { _ in
            admitted = true
            try! originalManifest.write(to: manifestURL, options: .atomic)
            return 1_000_000_000
        }
        let rejected = base.appendingPathComponent("alternate-before-decode")
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: rejected))
        XCTAssertFalse(admitted, "A nonmatching manifest must never initiate staging")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.path + ".partial"))
        XCTAssertEqual(try Data(contentsOf: manifestURL), substitute)

        // Changed after exact decode, before/during materialization: hold and
        // preserve the changed source and all original chunks.
        try originalManifest.write(to: manifestURL, options: .atomic)
        repository.availableBytes = { _ in
            try! substitute.write(to: manifestURL, options: .atomic)
            return 1_000_000_000
        }
        let stale = base.appendingPathComponent("stale-before-publication")
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: stale))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path + ".partial"))
        XCTAssertEqual(try Data(contentsOf: manifestURL), substitute)

        // An ABA after decoding cannot replace the exact decoded object used
        // to stream the raw bytes. A passing copy still contains the prior A.
        try originalManifest.write(to: manifestURL, options: .atomic)
        repository.availableBytes = { _ in
            try! substitute.write(to: manifestURL, options: .atomic)
            try! originalManifest.write(to: manifestURL, options: .atomic)
            return 1_000_000_000
        }
        let afterDecode = base.appendingPathComponent("after-decode-aba")
        try repository.materializeVerifiedReceipt(receipt, to: afterDecode)
        XCTAssertEqual(try Data(contentsOf: afterDecode.appendingPathComponent("capture")), original)
        XCTAssertEqual(try repository.identityStatus(receipt), .matches)
        repository.availableBytes = ChunkedBackupRepository.freeBytes
        XCTAssertEqual(try restored(other.id, "capture"), replacement, "ID-only restore unchanged")
    }

    func testPriorReceiptMaterializationRetainsOtherArtifactsOnCancellationOrFailure() throws {
        try put("sample", bytes(ChunkedBackupRepository.chunkSize * 2 + 17, seed: 63))
        try put("empty", Data())
        let prior = try commit(["sample", "empty"]).snapshot
        let receipt = try repository.verifyAndIdentify(prior.id)
        let manifest = repository.root.appendingPathComponent("snapshots/" + prior.id + ".json")
        let originalManifest = try Data(contentsOf: manifest)
        let retained = base.appendingPathComponent("existing")
        try Data("original".utf8).write(to: retained)
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: retained))
        XCTAssertEqual(try Data(contentsOf: retained), Data("original".utf8))
        let destination = base.appendingPathComponent("interrupted")
        let partial = destination.appendingPathExtension("partial")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false)
        let sentinel = partial.appendingPathComponent("sentinel")
        try Data("preserve".utf8).write(to: sentinel)
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: destination))
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("preserve".utf8))
        let canceled = base.appendingPathComponent("canceled")
        var checks = 0
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: canceled,
            cancelled: { checks += 1; return checks > 5 })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: canceled.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: canceled.path + ".partial"))
        let noSpace = base.appendingPathComponent("low-space")
        repository.availableBytes = { _ in 1 }
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: noSpace))
        XCTAssertFalse(FileManager.default.fileExists(atPath: noSpace.path + ".partial"))
        repository.availableBytes = ChunkedBackupRepository.freeBytes
        let chunk = try XCTUnwrap(chunkFiles().first)
        let originalChunk = try Data(contentsOf: chunk)
        let damaged = Data([0, 1])
        try damaged.write(to: chunk)
        let bad = base.appendingPathComponent("damaged")
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: bad))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path + ".partial"))
        XCTAssertEqual(try Data(contentsOf: chunk), damaged, "Read-only proof must not rewrite original chunk")
        try originalChunk.write(to: chunk)
        XCTAssertEqual(try Data(contentsOf: manifest), originalManifest)
        let lock = repository.root.appendingPathComponent(".lock")
        try FileManager.default.removeItem(at: lock)
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: base.appendingPathComponent("no-lock")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock.path), "Read-only proof cannot recreate source lock")
    }

    func testPriorReceiptMaterializationIndependentlyReadbacksPrivateCopyAndLocksSource() throws {
        let original = Data(repeating: 0x41, count: ChunkedBackupRepository.chunkSize + 17)
        let replacement = Data(repeating: 0x42, count: original.count)
        try put("capture", original)
        let prior = try commit(["capture"]).snapshot
        let receipt = try repository.verifyAndIdentify(prior.id)
        let copy = base.appendingPathComponent("same-length-control")
        var injected = false
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: copy, cancelled: {
            if !injected, let staged = self.receiptScratchChild(copy)?.appendingPathComponent("capture"),
               let size = (try? FileManager.default.attributesOfItem(atPath: staged.path)[.size]) as? NSNumber,
               size.int64Value == Int64(original.count) {
                injected = true
                try! replacement.write(to: staged)
            }
            return false
        }))
        XCTAssertTrue(injected, "Mutation occurs after the source was assembled, before independent readback")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path + ".partial"))
        XCTAssertEqual(try repository.identityStatus(receipt), .matches)

        let other = repository!
        let sourceFolder = source!
        var competingWriterBlocked = false
        repository.availableBytes = { _ in
            do { _ = try other.commit(folder: sourceFolder, files: [.init(path: "capture", expectedSHA256: nil)]) }
            catch { competingWriterBlocked = true }
            return 1_000_000_000
        }
        let locked = base.appendingPathComponent("locked-copy")
        try repository.materializeVerifiedReceipt(receipt, to: locked)
        XCTAssertTrue(competingWriterBlocked)
        XCTAssertEqual(try Data(contentsOf: locked.appendingPathComponent("capture")), original)
    }

    /// Fixture-only access to the actual operation-owned directory. Mutation
    /// tests must reach the real staged bytes, not an obsolete path.
    private func receiptScratchChild(_ destination: URL) -> URL? {
        let reserved = destination.appendingPathExtension("partial")
        let children = (try? FileManager.default.contentsOfDirectory(at: reserved,
                            includingPropertiesForKeys: nil))?.filter { $0.lastPathComponent.hasPrefix("proof-") }
        return children?.count == 1 ? children?.first : nil
    }

    func testPriorReceiptMaterializationFinalArbitraryPollAndParentReplacementCannotPublish() throws {
        let original = Data(repeating: 0x41, count: 300_007), replacement = Data(repeating: 0x42, count: original.count)
        try put("payload", original)
        let prior = try commit(["payload"]).snapshot
        let receipt = try repository.verifyAndIdentify(prior.id)
        var polls = 0
        let clean = base.appendingPathComponent("clean-poll-timing")
        try repository.materializeVerifiedReceipt(receipt, to: clean, cancelled: { polls += 1; return false })
        XCTAssertEqual(try Data(contentsOf: clean.appendingPathComponent("payload")), original)
        XCTAssertGreaterThan(polls, 0)
        let changed = base.appendingPathComponent("late-poll-changed")
        var tick = 0, injected = false
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: changed, cancelled: {
            tick += 1
            if tick == polls {
                let staged = self.receiptScratchChild(changed)!.appendingPathComponent("payload")
                XCTAssertEqual(try! Data(contentsOf: staged), original)
                try! replacement.write(to: staged)
                XCTAssertEqual(try! Data(contentsOf: staged), replacement)
                injected = true
            }
            return false
        }))
        XCTAssertTrue(injected, "Actual last callback mutated the real staged file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: changed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: changed.path + ".partial"))

        let scratch = base.appendingPathComponent("separate-private-scratch"), moved = base.appendingPathComponent("retained-private-scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        let root = repository.root
        var redirected = false
        repository.availableBytes = { _ in
            redirected = true
            try! FileManager.default.moveItem(at: scratch, to: moved)
            try! FileManager.default.createSymbolicLink(at: scratch, withDestinationURL: root)
            return 1_000_000_000
        }
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: scratch.appendingPathComponent("proof")))
        XCTAssertTrue(redirected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("proof").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("proof.partial").path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
        XCTAssertEqual(try repository.identityStatus(receipt), .matches)
    }

    func testPriorReceiptMaterializationOwnsPrivateReservationAndPreservesUnknownReplacement() throws {
        try put("payload", Data(repeating: 7, count: 300_007))
        let prior = try commit(["payload"]).snapshot
        let receipt = try repository.verifyAndIdentify(prior.id)
        let destination = base.appendingPathComponent("replace-outer")
        let reserved = destination.appendingPathExtension("partial")
        let retained = base.appendingPathComponent("original-reservation")
        var replaced = false
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: destination, cancelled: {
            if !replaced, self.receiptScratchChild(destination) != nil {
                replaced = true
                try! FileManager.default.moveItem(at: reserved, to: retained)
                try! FileManager.default.createDirectory(at: reserved, withIntermediateDirectories: false)
                try! Data("not owned by proof".utf8).write(to: reserved.appendingPathComponent("sentinel"))
            }
            return false
        }))
        XCTAssertTrue(replaced)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: reserved.appendingPathComponent("sentinel")), Data("not owned by proof".utf8))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: retained.path).isEmpty)

        let existingDestination = base.appendingPathComponent("late-destination-file")
        var occupied = false
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: existingDestination, cancelled: {
            if !occupied, self.receiptScratchChild(existingDestination) != nil {
                occupied = true
                try! Data("existing file".utf8).write(to: existingDestination)
            }
            return false
        }))
        XCTAssertTrue(occupied)
        XCTAssertEqual(try Data(contentsOf: existingDestination), Data("existing file".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: existingDestination.path + ".partial"))

        let clear = base.appendingPathComponent("token-clean")
        var cleanPolls = 0
        try repository.materializeVerifiedReceipt(receipt, to: clear, cancelled: { cleanPolls += 1; return false })
        let token = ChunkedBackupRepository.ReceiptProofCancellation()
        var currentPolls = 0
        let canceled = base.appendingPathComponent("trusted-token-cancel")
        XCTAssertThrowsError(try repository.materializeVerifiedReceipt(receipt, to: canceled, cancellation: token, cancelled: {
            currentPolls += 1
            if currentPolls == cleanPolls { token.cancel() }
            return false
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(token.isCancelled)
        XCTAssertEqual(currentPolls, cleanPolls)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canceled.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: canceled.path + ".partial"))
    }

    func testPriorReceiptMaterializationKeepsAuthenticatedManifestKeyBoundary() throws {
        repository.keys = try BackupKeys(master: Data(repeating: 0x41, count: 32))
        let original = bytes(300_000, seed: 64)
        try put("sample", original)
        let prior = try commit(["sample"]).snapshot
        let receipt = try repository.verifyAndIdentify(prior.id)
        XCTAssertEqual(receipt.version, 2)
        let destination = base.appendingPathComponent("encrypted-proof")
        try repository.materializeVerifiedReceipt(receipt, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sample")), original)
        var wrong = repository!
        wrong.keys = try BackupKeys(master: Data(repeating: 0x42, count: 32))
        XCTAssertThrowsError(try wrong.materializeVerifiedReceipt(receipt, to: base.appendingPathComponent("wrong-key")))
        wrong.keys = nil
        XCTAssertThrowsError(try wrong.materializeVerifiedReceipt(receipt, to: base.appendingPathComponent("missing-key")))
        XCTAssertEqual(try repository.identityStatus(receipt), .matches)
    }

    func testUnchangedBackupWritesNoPayload() throws {
        try put("a", bytes(1_000_000, seed: 3))
        _ = try commit(["a"])
        let second = try commit(["a"], at: day)
        XCTAssertEqual(second.statistics.newChunks, 0)
        XCTAssertEqual(second.statistics.writtenBytes, 0)
    }

    func testModificationAndDeletionRestorePerSnapshot() throws {
        let size = ChunkedBackupRepository.chunkSize
        let original = bytes(size * 4, seed: 4)
        var changed = original
        changed[size * 2] ^= 0xFF
        try put("db", original); try put("gone", bytes(100, seed: 5))
        let first = try commit(["db", "gone"])
        try put("db", changed)
        let second = try commit(["db"], at: day)
        XCTAssertEqual(second.statistics.newChunks, 1)
        XCTAssertEqual(try restored(first.snapshot.id, "db"), original)
        XCTAssertEqual(try restored(second.snapshot.id, "db"), changed)
        XCTAssertEqual(second.snapshot.files.map(\.path), ["db"])
    }

    func testCorruptionIsDetectedThenRepairedByNextBackup() throws {
        let data = bytes(500, seed: 6)
        try put("a", data)
        let first = try commit(["a"])
        try Data([0, 1, 2, 3]).write(to: try XCTUnwrap(chunkFiles().first))
        XCTAssertThrowsError(try repository.verify(first.snapshot.id))
        let out = base.appendingPathComponent("broken")
        XCTAssertThrowsError(try repository.materialize(first.snapshot.id, to: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + ".partial"))
        XCTAssertEqual(try commit(["a"], at: day).statistics.newChunks, 1)
        try repository.verify(first.snapshot.id)
    }

    func testInterruptedAndChangedSourcePublishNothing() throws {
        try put("a", bytes(600_000, seed: 7))
        var calls = 0
        XCTAssertThrowsError(try repository.commit(folder: source, files: [.init(path: "a", expectedSHA256: nil)],
                                                   cancelled: { calls += 1; return calls > 1 }))
        XCTAssertThrowsError(try repository.commit(folder: source, files: [.init(path: "a", expectedSHA256: "00")]))
        XCTAssertTrue(try repository.snapshots().isEmpty)
        let leftover = repository.root.appendingPathComponent("snapshots/x.json.partial")
        try Data("half".utf8).write(to: leftover)
        let done = try commit(["a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        try repository.verify(done.snapshot.id)
    }

    func testRetentionKeepsSharedChunksAndNewestSnapshot() throws {
        try put("shared", bytes(1000, seed: 8)); try put("old", bytes(1000, seed: 9))
        _ = try commit(["shared", "old"])
        let second = try commit(["shared"], at: day)
        try repository.prune(olderThan: Date.distantFuture)
        XCTAssertEqual(try repository.snapshots().map(\.id), [second.snapshot.id])
        XCTAssertEqual(chunkFiles().count, 1)
        try repository.verify(second.snapshot.id)
    }

    func testRetentionDeletesNothingWhenAManifestIsUnreadable() throws {
        try put("old", bytes(1000, seed: 10))
        _ = try commit(["old"])
        try Data("{".utf8).write(to: repository.root.appendingPathComponent("snapshots/bad.json"))
        let before = chunkFiles().count
        XCTAssertThrowsError(try repository.prune(olderThan: Date.distantFuture))
        XCTAssertEqual(chunkFiles().count, before)
    }

    func testConcurrentOperationIsRefused() throws {
        try put("a", bytes(600_000, seed: 12))
        var rejected = false
        _ = try repository.commit(folder: source, files: [.init(path: "a", expectedSHA256: nil)], cancelled: {
            if !rejected { rejected = (try? self.repository.prune(olderThan: Date.distantFuture)) == nil }
            return false
        })
        XCTAssertTrue(rejected)
    }

    func testInsufficientSpaceAndUnsafePathsAreRefused() throws {
        try put("a", bytes(10, seed: 11))
        repository.availableBytes = { _ in 0 }
        XCTAssertThrowsError(try commit(["a"]))
        repository.availableBytes = ChunkedBackupRepository.freeBytes
        for path in ["../a", "/a", "a//b", ""] { XCTAssertThrowsError(try commit([path]), path) }
        XCTAssertTrue(try repository.snapshots().isEmpty)
    }
}

final class IncrementalDailyBackupTests: XCTestCase {
    /// Real staging pipeline -> snapshot -> materialize -> existing restore validation.
    func testSnapshotRestoresThroughExistingValidation() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("daily-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support")
        let documents = base.appendingPathComponent("documents")
        let captures = documents.appendingPathComponent("captures")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.createDirectory(at: captures, withIntermediateDirectories: true)
        let payload = Data(repeating: 7, count: 700_000)
        try payload.write(to: captures.appendingPathComponent("one.raw"))
        var repository = DailyLocalBackup.repository(in: base.appendingPathComponent("backups"))
        repository.reserveBytes = 0

        let published = try PersistenceDiagnostics.write(
            support: support, documents: documents, preferencesProvider: { [:] },
            destinationDirectory: base.appendingPathComponent("staging"), fullBackup: true,
            packager: { folder, manifest in
                try DailyLocalBackup.publishSnapshot(folder: folder, manifest: manifest,
                                                     repository: repository, now: Date())
            })

        let out = base.appendingPathComponent("restored")
        try repository.materialize(published.deletingPathExtension().lastPathComponent, to: out)
        _ = try StrapBackup.validate(out)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("captures/one.raw")), payload)
    }
}

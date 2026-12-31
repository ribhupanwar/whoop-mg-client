import Foundation
import SQLite3
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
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

    private func selectedPriorFixture(prefixless: Bool = false, issueSQL: String? = nil,
                                      innerPurpose: String = "strap-backup",
                                      transformInnerRecords: ([PersistenceDiagnostics.FileRecord]) -> [PersistenceDiagnostics.FileRecord] = { $0 },
                                      extraOuterPaths: [String] = [],
                                      publishThroughDailyBackup: Bool = false)
        throws -> (DailyLocalBackup.VerifiedReceipt,Int64,Data,ChunkedBackupRepository.Snapshot) {
        let fm=FileManager.default
        let captures=source.appendingPathComponent("captures",isDirectory:true)
        try fm.createDirectory(at:captures,withIntermediateDirectories:true)
        let capture=bytes(ChunkedBackupRepository.chunkSize*2+37,seed:91)
        let relative="captures/"+priorCaptureName
        try capture.write(to:source.appendingPathComponent(relative))
        try bytes(ChunkedBackupRepository.chunkSize*4+15,seed:92).write(to:captures.appendingPathComponent("unrelated.jsonl"))
        let preferencesURL=source.appendingPathComponent("persisted-records.plist")
        if publishThroughDailyBackup {
            // The real publisher runs the streaming preference validator.
            // Use a valid XML plist and one actual allowlisted settings key.
            let key="strap.settings.v1"
            XCTAssertTrue(PersistenceDiagnostics.permittedKey(key))
            let plist=try PropertyListSerialization.data(fromPropertyList:[key:Data("{}".utf8)],format:.xml,options:0)
            try plist.write(to:preferencesURL)
        } else {
            // Preserve the original selected-reader-only fixture bytes.
            try Data("synthetic preferences".utf8).write(to:preferencesURL)
        }
        let history=source.appendingPathComponent("history.sqlite")
        let seedHistory: URL
        if publishThroughDailyBackup {
            // Exercise the actual producer's online copy from a separate,
            // owned synthetic WAL source into a fresh unpublished destination.
            seedHistory=base.appendingPathComponent("publisher-source-"+UUID().uuidString+".sqlite")
            guard !fm.fileExists(atPath:history.path), !fm.fileExists(atPath:seedHistory.path) else {
                XCTFail("Synthetic publisher fixture requires fresh source and destination")
                throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
            }
        } else {
            seedHistory=history
            if fm.fileExists(atPath:history.path) { try fm.removeItem(at:history) }
        }
        // Actual production schema, private synthetic file. No live history.
        do { _=try HistoryDatabase(url:seedHistory) }
        var handle: OpaquePointer?
        let opened=sqlite3_open_v2(seedHistory.path,&handle,SQLITE_OPEN_READWRITE,nil)
        guard opened==SQLITE_OK,let handle else {
            sqlite3_close(handle)
            XCTFail("Cannot open synthetic prior history")
            throw ChunkedBackupRepository.PriorCaptureEvidenceFailure.unavailable
        }
        let digest=PersistenceDiagnostics.digest(capture)
        let prefix=prefixless ? "0,NULL" : "\(capture.count),'\(digest)'"
        let journalMode=publishThroughDailyBackup ? "WAL" : "DELETE"
        let sql="""
            PRAGMA journal_mode=\(journalMode);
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
        let publisherSummary: PersistenceDiagnostics.DatabaseRecord?
        if publishThroughDailyBackup {
            // Use the real producer, which closes and normalizes its private
            // copied destination, verifies persisted DELETE mode and sidecar
            // absence, and inspects its schema before any fixture hash.
            do {
                publisherSummary=try PersistenceDiagnostics.snapshot(seedHistory,to:history)
            } catch {
                XCTFail("Synthetic publisher fixture failed actual private SQLite snapshot")
                throw error
            }
            do {
                try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(history)
            } catch {
                XCTFail("Synthetic publisher fixture failed private-copy structural verification")
                throw error
            }
        } else {
            publisherSummary=nil
        }
        let names=["history.sqlite",relative,"captures/unrelated.jsonl","persisted-records.plist"]
        let records=try names.map {try PersistenceDiagnostics.fileRecord(source.appendingPathComponent($0),relativePath:$0)}
        let date=Date(timeIntervalSince1970:1_700_000_000)
        let summary: PersistenceDiagnostics.DatabaseRecord
        if let publisherSummary {
            summary=publisherSummary
        } else {
            summary=try PersistenceDiagnostics.inspectSnapshot(history)
        }
        if publishThroughDailyBackup {
            do {
                try BackupSQLiteIntegrity.requireStandaloneFile(history)
            } catch {
                XCTFail("Synthetic publisher fixture failed standalone recheck after snapshot verification")
                throw error
            }
        }
        let manifest=PersistenceDiagnostics.Manifest(formatVersion:1,purpose:innerPurpose,createdAt:date,
            bundleIdentifier:"synthetic.test",build:"fixture",algorithmVersion:1,database:summary,
            files:transformInnerRecords(records),
            persistedRecords:[],missing:[],note:"synthetic selected proof fixture",deviceIdentity:nil)
        let encoder=JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to:source.appendingPathComponent("manifest.json"))
        let snap: ChunkedBackupRepository.Snapshot
        let identity: ChunkedBackupRepository.SnapshotIdentity
        let innerCreatedAt: Date
        if publishThroughDailyBackup {
            let verified: DailyLocalBackup.VerifiedSnapshot
            do {
                verified=try DailyLocalBackup.publishVerifiedSnapshot(folder:source,manifest:manifest,
                    repository:repository,now:date)
            } catch {
                XCTFail("Synthetic publisher fixture failed actual verified publication")
                throw error
            }
            identity=verified.identity
            innerCreatedAt=verified.innerCreatedAt
            snap=try XCTUnwrap(repository.snapshots().first(where:{$0.id==identity.id}))
        } else {
            snap=try repository.commit(folder:source,files:(names+["manifest.json"]+extraOuterPaths).map {
                .init(path:$0,expectedSHA256:nil)
            },now:date).snapshot
            identity=try repository.verifyAndIdentify(snap.id)
            innerCreatedAt=date
        }
        let receipt=DailyLocalBackup.VerifiedReceipt(version:1,identity:identity,innerCreatedAt:innerCreatedAt,
            verifiedAt:date.addingTimeInterval(1))
        return (receipt,Int64(records.first(where:{$0.path=="history.sqlite"})!.bytes),capture,snap)
    }

    func testRecoveryPreviewReportRetainsOutcomesAndOnlyAddsFixedPriorStage() {
        for stage in ChunkedBackupRepository.PriorEvidenceStage.allCases {
            let report = BackupRecoveryPreview.Report(.priorUnavailable, priorStage: stage)
            XCTAssertEqual(report.outcome, .priorUnavailable)
            XCTAssertEqual(report.priorStage, stage)
            XCTAssertTrue(report.message.hasPrefix(BackupRecoveryPreview.priorUnavailable.message))
            XCTAssertTrue(report.message.contains("This is not a verified backup."))
            XCTAssertTrue(report.message.contains("Check stopped at:"))
            XCTAssertFalse(report.message.contains(priorCaptureName))
            XCTAssertFalse(report.message.contains("synthetic-owner"))
        }
        let others: [BackupRecoveryPreview] = [.candidate, .noCandidate, .noPriorReceipt,
            .insufficientSpace, .currentUnavailable, .evidenceMismatch, .cancelled, .alreadyChecking]
        for outcome in others {
            let report = BackupRecoveryPreview.Report(outcome, priorStage: .outerManifest)
            XCTAssertEqual(report.outcome, outcome)
            XCTAssertNil(report.priorStage)
            XCTAssertEqual(report.message, outcome.message)
        }
        XCTAssertEqual(BackupRecoveryPreview.Report(.priorUnavailable).priorStage, .unspecified)
    }

    func testPriorDiagnosticsClassifyRealReadFailuresWithoutChangingLegacyResult() throws {
        let fm = FileManager.default
        let target = base.appendingPathComponent("classified-proof")
        let (receipt, dbBytes, _, snapshot) = try selectedPriorFixture()
        repository.availableBytes = { _ in dbBytes }
        let alternate = "capture-20261226-010203-00000000-1111-2222-3333-444444444444.jsonl"
        func expect(_ stage: ChunkedBackupRepository.PriorEvidenceStage,
                    name: String? = nil, destination: URL? = nil,
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt,
                captureName: name ?? priorCaptureName, scratchDestination: destination ?? target,
                includeRedactedStage: true), file: file, line: line) { error in
                XCTAssertEqual((error as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, stage,
                               file: file, line: line)
                XCTAssertFalse(error.localizedDescription.contains(self.priorCaptureName))
                XCTAssertFalse(error.localizedDescription.contains(receipt.identity.id))
            }
            XCTAssertFalse(fm.fileExists(atPath: target.path))
            XCTAssertFalse(fm.fileExists(atPath: target.path + ".partial"))
        }
        let proof = try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, includeRedactedStage: true)
        XCTAssertEqual(proof.stagedDatabaseBytes, dbBytes)
        expect(.receiptOrContext, name: "unsupported.jsonl")
        expect(.selectedCaptureAbsent, name: alternate)
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt, captureName: alternate,
            scratchDestination: target)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.PriorCaptureEvidenceFailure, .unavailable)
        }

        let lock = repository.root.appendingPathComponent(".lock")
        let lockBefore = try Data(contentsOf: lock)
        try fm.removeItem(at: lock)
        expect(.repositoryUnavailable)
        try lockBefore.write(to: lock)

        let manifest = repository.root.appendingPathComponent("snapshots/" + snapshot.id + ".json")
        let manifestBefore = try Data(contentsOf: manifest)
        try fm.removeItem(at: manifest)
        expect(.outerManifest)
        try manifestBefore.write(to: manifest)

        let occupied = base.appendingPathComponent("occupied")
        let sentinel = Data("untouched".utf8)
        try sentinel.write(to: occupied)
        expect(.scratchDestination, destination: occupied)
        XCTAssertEqual(try Data(contentsOf: occupied), sentinel)

        let raw = try XCTUnwrap(snapshot.files.first { $0.path == "captures/" + priorCaptureName })
        let chunk = try XCTUnwrap(raw.chunks.first)
        let chunkURL = repository.root.appendingPathComponent("chunks/" + String(chunk.prefix(2)) + "/" + chunk)
        let chunkBefore = try Data(contentsOf: chunkURL)
        try fm.removeItem(at: chunkURL)
        expect(.selectedFileReadOrIO)
        try chunkBefore.write(to: chunkURL)

        repository.availableBytes = { _ in 0 }
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, includeRedactedStage: true)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.PriorCaptureEvidenceFailure, .insufficientSpace)
        }
        let cancelled = ChunkedBackupRepository.ReceiptProofCancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, cancellation: cancelled, includeRedactedStage: true)) {
            XCTAssertTrue($0 is CancellationError)
        }

        // External disappearance after initial exact manifest observation:
        // only this synthetic fixture is mutated, never an installed archive.
        var removed = false
        repository.availableBytes = { _ in
            if !removed { removed = true; try? fm.removeItem(at: manifest) }
            return dbBytes
        }
        expect(.priorRecheck)
        XCTAssertTrue(removed)
        XCTAssertFalse(fm.fileExists(atPath: manifest.path))
        try manifestBefore.write(to: manifest)
        repository.availableBytes = { _ in dbBytes }
        XCTAssertEqual(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, includeRedactedStage: true).rawSHA256, proof.rawSHA256)
        XCTAssertEqual(try repository.identityStatus(receipt.identity), .matches)
    }

    func testPriorDiagnosticSeparatesInnerManifestDatabaseAndArchivedRowFailure() throws {
        let target = base.appendingPathComponent("classified-row-proof")
        func check(_ stage: ChunkedBackupRepository.PriorEvidenceStage,
                   _ fixture: (DailyLocalBackup.VerifiedReceipt, Int64, Data, ChunkedBackupRepository.Snapshot),
                   file: StaticString = #filePath, line: UInt = #line) {
            repository.availableBytes = { _ in fixture.1 }
            XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(fixture.0,
                captureName: priorCaptureName, scratchDestination: target,
                includeRedactedStage: true), file: file, line: line) { error in
                XCTAssertEqual((error as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, stage,
                               file: file, line: line)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path + ".partial"))
        }
        check(.innerManifestOrFileMap, try selectedPriorFixture(innerPurpose: "synthetic-not-backup"))
        repository.availableBytes = { _ in Int64.max }
        check(.priorRow, try selectedPriorFixture(prefixless: true))
        repository.availableBytes = { _ in Int64.max }
        check(.priorRow, try selectedPriorFixture(issueSQL: "DELETE FROM capture_inventory"))
        repository.availableBytes = { _ in Int64.max }
        check(.priorDatabase, try selectedPriorFixture(issueSQL:
            "INSERT INTO history_meta(key,value) VALUES(CAST('backup-capture-metadata-v1:synthetic' AS BLOB),'{}')"))
    }

    func testPriorDiagnosticReceiptAndKeyStageLeavesReceiptAndKeysUnchanged() async throws {
        let support = base.appendingPathComponent("support", isDirectory: true)
        repository = ChunkedBackupRepository(root: support.appendingPathComponent("daily-backups/repository", isDirectory: true))
        repository.reserveBytes = 0
        repository.keys = try BackupKeys(master: bytes(32, seed: 95))
        let (receipt, _, _, _) = try selectedPriorFixture()
        XCTAssertEqual(receipt.identity.version, 2)
        let suite = "classified-evidence-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let actor = DailyLocalBackup()
        let store = InMemoryBackupKeyStore()
        do {
            _ = try await actor.inspectRecordedPriorCaptureEvidence(filename: priorCaptureName,
                supportDirectory: support, defaults: defaults, keyStore: store, includeRedactedStage: true)
            XCTFail("Missing receipt cannot authorize inspection")
        } catch {
            XCTAssertEqual((error as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, .receiptOrContext)
        }
        try DailyLocalBackup.recordVerified(.init(identity: receipt.identity, innerCreatedAt: receipt.innerCreatedAt),
            defaults: defaults, verifiedAt: receipt.verifiedAt)
        let before = defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey)
        // This sealed test snapshot has no existing envelope or key.
        do {
            _ = try await actor.inspectRecordedPriorCaptureEvidence(filename: priorCaptureName,
                expectedReceipt: receipt, supportDirectory: support, defaults: defaults,
                keyStore: store, includeRedactedStage: true)
            XCTFail("Missing envelope cannot authorize inspection")
        } catch {
            XCTAssertEqual((error as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, .keyOrEnvelope)
        }
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), before)
        XCTAssertNil(store.key)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["daily-backups"])
    }

    func testRecoveryPreviewReportDoesNotSkipFirstAbsentCandidateToAnotherProvablePrior() async throws {
        let fm = FileManager.default
        let support = base.appendingPathComponent("support", isDirectory: true)
        repository = ChunkedBackupRepository(root: support.appendingPathComponent("daily-backups/repository", isDirectory: true))
        repository.reserveBytes = 0
        let (receipt, dbBytes, capture, _) = try selectedPriorFixture()
        let current = base.appendingPathComponent("current", isDirectory: true)
        let captures = current.appendingPathComponent("captures", isDirectory: true)
        try fm.createDirectory(at: captures, withIntermediateDirectories: true)
        let history = current.appendingPathComponent("history.sqlite")
        try fm.copyItem(at: source.appendingPathComponent("history.sqlite"), to: history)
        let alternate = "capture-20261224-010203-00000000-1111-2222-3333-444444444444.jsonl"
        try capture.write(to: captures.appendingPathComponent(priorCaptureName))
        try capture.write(to: captures.appendingPathComponent(alternate))
        var handle: OpaquePointer?
        guard sqlite3_open_v2(history.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let handle else { sqlite3_close(handle); return XCTFail("Synthetic current database unavailable") }
        // Both rows satisfy candidate selection. The earlier filename is not
        // in the recorded prior manifest; the second retains a complete prior
        // receipt-bound proof. Do not silently inspect the second instead.
        let sql = """
            UPDATE capture_inventory SET prefix_bytes=0,prefix_sha256=NULL;
            INSERT INTO capture_inventory(filename,source,source_confidence,file_size,modified_unix,byte_offset,
                v18_complete,revision_complete,status,retained_bytes,prefix_bytes,prefix_sha256,decoded_offset,committed_offset)
            SELECT '\(alternate)',source,source_confidence,file_size,modified_unix,byte_offset,
                v18_complete,revision_complete,status,retained_bytes,0,NULL,decoded_offset,committed_offset
            FROM capture_inventory WHERE filename='\(priorCaptureName)';
            """
        let updated = sqlite3_exec(handle, sql, nil, nil, nil)
        let closed = sqlite3_close(handle)
        XCTAssertEqual(updated, SQLITE_OK)
        XCTAssertEqual(closed, SQLITE_OK)
        let suite = "classified-preview-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try DailyLocalBackup.recordVerified(.init(identity: receipt.identity, innerCreatedAt: receipt.innerCreatedAt),
            defaults: defaults, verifiedAt: receipt.verifiedAt)
        XCTAssertEqual(CaptureSourceRegistry.register(filename: alternate, source: "synthetic-owner", defaults: defaults), .registered)
        XCTAssertEqual(CaptureSourceRegistry.register(filename: priorCaptureName, source: "synthetic-owner", defaults: defaults), .registered)
        let receiptBefore = defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey)
        let writer = HistoricalArchiveWriter(url: current.appendingPathComponent("history.json"), captureDirectory: captures)
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int,Error>) in
            writer.flush { continuation.resume(with: $0) }
        }
        let reader = try XCTUnwrap(writer.backupRecoveryPreviewReader())
        let cancel = BackupRecoveryReadCancellation()
        let selected = try await reader.firstCandidate(cancellation: cancel)
        XCTAssertEqual(selected, alternate)
        let firstBefore = try await reader.observe(filename: alternate, isolatedDefaultsSuite: suite, cancellation: cancel)
        let secondBefore = try await reader.observe(filename: priorCaptureName, isolatedDefaultsSuite: suite, cancellation: cancel)

        // Independently prove the second prior record and same synthetic raw
        // file are present. This is not a global closed-capture lease and does
        // not authorize repair; the full preview must still hold at candidate 1.
        repository.availableBytes = { _ in dbBytes }
        let otherProof = try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: base.appendingPathComponent("second-proof"), includeRedactedStage: true)
        XCTAssertEqual(otherProof.archived.source, secondBefore.database.row.source)
        XCTAssertEqual(otherProof.archived.sourceConfidence, secondBefore.database.row.sourceConfidence)
        XCTAssertEqual(otherProof.rawBytes, secondBefore.database.row.fileSize)
        XCTAssertEqual(otherProof.archived.byteOffset, secondBefore.database.row.byteOffset)
        XCTAssertEqual(otherProof.archived.committedOffset, secondBefore.database.row.committedOffset)
        XCTAssertEqual(otherProof.archived.decodedOffset, secondBefore.database.row.decodedOffset)
        XCTAssertEqual(otherProof.archived.retainedBytes, secondBefore.database.row.retainedBytes)
        XCTAssertEqual(otherProof.rawSHA256, PersistenceDiagnostics.digest(
            try Data(contentsOf: captures.appendingPathComponent(priorCaptureName))))
        XCTAssertEqual(otherProof.archived.prefixBytes, otherProof.rawBytes)
        XCTAssertEqual(secondBefore.database.row.prefixBytes, 0)
        XCTAssertNil(secondBefore.database.row.prefixSha256)

        let report = await BackupRecoveryPreview.checkReport(reader: reader, supportDirectory: support, isolatedDefaultsSuite: suite)
        XCTAssertEqual(report.outcome, .priorUnavailable)
        XCTAssertEqual(report.priorStage, .selectedCaptureAbsent)
        XCTAssertFalse(report.message.contains(alternate))
        XCTAssertFalse(report.message.contains(priorCaptureName))
        XCTAssertTrue(report.message.contains("not a verified backup"))
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), receiptBefore)
        XCTAssertEqual(try repository.identityStatus(receipt.identity), .matches)
        let stillFirst = try await reader.firstCandidate(cancellation: cancel)
        let firstAfter = try await reader.observe(filename: alternate, isolatedDefaultsSuite: suite, cancellation: cancel)
        let secondAfter = try await reader.observe(filename: priorCaptureName, isolatedDefaultsSuite: suite, cancellation: cancel)
        XCTAssertEqual(stillFirst, alternate)
        XCTAssertEqual(firstAfter, firstBefore)
        XCTAssertEqual(secondAfter, secondBefore)
        XCTAssertEqual(try Data(contentsOf: captures.appendingPathComponent(alternate)), capture)
        XCTAssertEqual(try Data(contentsOf: captures.appendingPathComponent(priorCaptureName)), capture)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: support.path), ["daily-backups"])
    }

    /// Actual execute-only ancestor fixture (not a fabricated POSIX result).
    /// Path traversal into the private tree remains available, but opening
    /// the directory above its scratch parent for reading is denied.
    func testPriorScratchStrictAncestorDoesNotOpenBeyondPrivateTree() throws {
        let fm = FileManager.default
        let restricted = base.appendingPathComponent("restricted-ancestor", isDirectory: true)
        let support = restricted.appendingPathComponent("support", isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        repository = ChunkedBackupRepository(root: support.appendingPathComponent("daily-backups/repository", isDirectory: true))
        repository.reserveBytes = 0
        let (receipt, dbBytes, capture, _) = try selectedPriorFixture()
        repository.availableBytes = { _ in dbBytes }
        let permissions = try XCTUnwrap(fm.attributesOfItem(atPath: restricted.path)[.posixPermissions])
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o111)], ofItemAtPath: restricted.path)
        defer { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: restricted.path) }
        let parent = open(support.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return XCTFail("Private fixture parent is not accessible") }
        defer { close(parent) }
        let denied = openat(parent, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if denied >= 0 {
            close(denied)
            // A privileged host can defeat discretionary permissions. The
            // separate DEBUG deny-only regression still tests the boundary.
            throw XCTSkip("Runner cannot induce actual directory read denial")
        }
        XCTAssertEqual(errno, EACCES, "The old traversal actually fails at the restricted ancestor")

        let target = support.appendingPathComponent("selected-proof")
        let proof = try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, includeRedactedStage: true)
        XCTAssertEqual(proof.stagedDatabaseBytes, dbBytes)
        XCTAssertEqual(proof.rawSHA256, PersistenceDiagnostics.digest(capture))
        XCTAssertEqual(try repository.identityStatus(receipt.identity), .matches)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(fm.fileExists(atPath: target.path + ".partial"))
    }

    #if DEBUG
    func testPriorScratchDenyOnlyBoundaryNeverAcceptsUnrelatedOrUnsafePaths() throws {
        let fm = FileManager.default
        let support = base.appendingPathComponent("private-support", isDirectory: true)
        repository = ChunkedBackupRepository(root: support.appendingPathComponent("daily-backups/repository", isDirectory: true))
        repository.reserveBytes = 0
        let (receipt, dbBytes, capture, _) = try selectedPriorFixture()
        repository.availableBytes = { _ in dbBytes }
        // This test value can only deny a real open above the pinned parent.
        repository.denyReceiptScratchAscentAboveParentForTesting = true
        let target = support.appendingPathComponent("selected-proof")
        let proof = try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, includeRedactedStage: true)
        XCTAssertEqual(proof.rawSHA256, PersistenceDiagnostics.digest(capture))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(fm.fileExists(atPath: target.path + ".partial"))

        func expect(_ stage: ChunkedBackupRepository.PriorEvidenceStage, destination: URL,
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
                scratchDestination: destination, includeRedactedStage: true), file: file, line: line) {
                XCTAssertEqual(($0 as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, stage, file: file, line: line)
            }
        }

        let unrelated = base.appendingPathComponent("unrelated", isDirectory: true)
        try fm.createDirectory(at: unrelated, withIntermediateDirectories: true)
        let unrelatedTarget = unrelated.appendingPathComponent("proof")
        expect(.scratchContainment, destination: unrelatedTarget)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: unrelated.path).isEmpty)
        let same = repository.root.appendingPathComponent("proof")
        expect(.scratchContainment, destination: same)
        XCTAssertFalse(fm.fileExists(atPath: same.path))
        XCTAssertFalse(fm.fileExists(atPath: same.path + ".partial"))

        // With the deny-only seam off, the ordinary containment proof must
        // reject a descendant by actual ancestor identity, not the seam.
        repository.denyReceiptScratchAscentAboveParentForTesting = false
        let descendant = repository.root.appendingPathComponent("descendant", isDirectory: true)
        try fm.createDirectory(at: descendant, withIntermediateDirectories: true)
        expect(.scratchContainment, destination: descendant.appendingPathComponent("proof"))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: descendant.path).isEmpty)
        let symlink = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: support)
        expect(.scratchPin, destination: symlink.appendingPathComponent("alias-proof"))
        XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("alias-proof").path))

        repository.denyReceiptScratchAscentAboveParentForTesting = true
        let occupied = support.appendingPathComponent("occupied")
        let sentinel = Data("unowned".utf8)
        try sentinel.write(to: occupied)
        expect(.scratchDestination, destination: occupied)
        XCTAssertEqual(try Data(contentsOf: occupied), sentinel)

        // Replace the actual parent after initial successful positive proof
        // in the existing capacity callback. Neither name can be adopted.
        let retained = base.appendingPathComponent("retained-support")
        var redirected = false
        var redirectError: Error?
        repository.availableBytes = { _ in
            if !redirected {
                do {
                    try fm.moveItem(at: support, to: retained)
                    try fm.createSymbolicLink(at: support, withDestinationURL: retained.appendingPathComponent("daily-backups/repository"))
                    redirected = true
                } catch { redirectError = error }
            }
            return dbBytes
        }
        expect(.scratchPin, destination: support.appendingPathComponent("redirected-proof"))
        XCTAssertNil(redirectError)
        XCTAssertTrue(redirected)
        XCTAssertFalse(fm.fileExists(atPath: retained.appendingPathComponent("redirected-proof").path))
        XCTAssertFalse(fm.fileExists(atPath: retained.appendingPathComponent("redirected-proof.partial").path))
        XCTAssertFalse(fm.fileExists(atPath: retained.appendingPathComponent("daily-backups/repository/redirected-proof").path))
        XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("occupied")), sentinel)
        if redirected {
            try fm.removeItem(at: support) // test-created symlink only
            try fm.moveItem(at: retained, to: support)
        }
        repository.denyReceiptScratchAscentAboveParentForTesting = false
        repository.availableBytes = { _ in dbBytes }
        XCTAssertEqual(try repository.identityStatus(receipt.identity), .matches)
        XCTAssertEqual(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: target, includeRedactedStage: true).rawSHA256, proof.rawSHA256)
    }
    #endif

    func testPriorScratchReservationAndCleanupDenialLeaveReceiptAndEvidenceUnchanged() throws {
        // These specific permission failures require a nonprivileged process.
        // The other containment/identity regressions are not permission-dependent.
        guard geteuid() != 0 else { throw XCTSkip("Privileged runner cannot enforce scratch write denial") }
        let fm = FileManager.default
        let support = base.appendingPathComponent("private-support", isDirectory: true)
        repository = ChunkedBackupRepository(root: support.appendingPathComponent("daily-backups/repository", isDirectory: true))
        repository.reserveBytes = 0
        let (receipt, dbBytes, capture, _) = try selectedPriorFixture()
        let original = try XCTUnwrap(fm.attributesOfItem(atPath: support.path)[.posixPermissions])
        defer { try? fm.setAttributes([.posixPermissions: original], ofItemAtPath: support.path) }

        let reservedTarget = support.appendingPathComponent("no-reservation")
        var deniedReservation = false
        repository.availableBytes = { _ in
            if !deniedReservation {
                do {
                    try fm.setAttributes([.posixPermissions: NSNumber(value: 0o500)], ofItemAtPath: support.path)
                    deniedReservation = true
                } catch { XCTFail("Cannot set synthetic scratch permission") }
            }
            return dbBytes
        }
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: reservedTarget, includeRedactedStage: true)) {
            XCTAssertEqual(($0 as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, .scratchReservation)
        }
        XCTAssertTrue(deniedReservation)
        try fm.setAttributes([.posixPermissions: original], ofItemAtPath: support.path)
        XCTAssertFalse(fm.fileExists(atPath: reservedTarget.path))
        XCTAssertFalse(fm.fileExists(atPath: reservedTarget.path + ".partial"))

        let cleanupTarget = support.appendingPathComponent("no-cleanup")
        var lockedStage: URL?
        var stagePermissions: Any?
        defer {
            if let stage = lockedStage, let permissions = stagePermissions {
                try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: stage.path)
            }
        }
        repository.availableBytes = { _ in
            // After the actual DB bytes are fully staged, before final
            // independent verification and cleanup, deny unlinking the file.
            if lockedStage == nil, let stage = self.receiptScratchChild(cleanupTarget),
               let size = (try? fm.attributesOfItem(atPath: stage.appendingPathComponent("history.sqlite").path)[.size]) as? NSNumber,
               size.int64Value == dbBytes {
                do {
                    stagePermissions = try fm.attributesOfItem(atPath: stage.path)[.posixPermissions]
                    try fm.setAttributes([.posixPermissions: NSNumber(value: 0o500)], ofItemAtPath: stage.path)
                    lockedStage = stage
                } catch { XCTFail("Cannot set synthetic cleanup permission") }
            }
            return dbBytes
        }
        XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: cleanupTarget, includeRedactedStage: true)) {
            XCTAssertEqual(($0 as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage, .scratchCleanup)
        }
        let stage = try XCTUnwrap(lockedStage)
        XCTAssertTrue(fm.fileExists(atPath: stage.appendingPathComponent("history.sqlite").path))
        XCTAssertFalse(fm.fileExists(atPath: cleanupTarget.path))
        XCTAssertEqual(try repository.identityStatus(receipt.identity), .matches)
        repository.availableBytes = { _ in dbBytes }
        let next = support.appendingPathComponent("next-proof")
        XCTAssertEqual(try repository.inspectPriorCaptureEvidence(receipt, captureName: priorCaptureName,
            scratchDestination: next, includeRedactedStage: true).rawSHA256, PersistenceDiagnostics.digest(capture))
    }

    func testPriorObservationMetadataUsesRealPublisherWithoutMaterializingLiveSQLite() throws {
        // These are synthetic stand-ins, not the app's live files. Exercise
        // the actual producer's size-only FileRecord and outer publication map.
        let live=base.appendingPathComponent("observed-source",isDirectory:true)
        try FileManager.default.createDirectory(at:live,withIntermediateDirectories:true)
        var observations=[PersistenceDiagnostics.FileRecord]()
        for name in ["strap-history-v18.sqlite",BandMetricsStorage.filename] {
            for (index,suffix) in ["","-wal","-shm"].enumerated() {
                let url=live.appendingPathComponent(name+suffix)
                try Data(repeating:UInt8(index),count:index*13).write(to:url)
                let record=PersistenceDiagnostics.observedRecord(url,relativePath:"source-inventory/"+url.lastPathComponent)
                XCTAssertEqual(record.bytes,index*13)
                XCTAssertEqual(record.sha256,PersistenceDiagnostics.unreadLiveFileDigest)
                observations.append(record)
            }
        }
        XCTAssertEqual(observations.count,6)
        let (receipt,dbBytes,capture,snapshot)=try selectedPriorFixture(
            transformInnerRecords:{$0+observations},publishThroughDailyBackup:true)
        XCTAssertFalse(snapshot.files.contains(where:{$0.path.hasPrefix("source-inventory/")}))
        XCTAssertEqual(Set(snapshot.files.map { $0.path }),
            Set(["history.sqlite","captures/"+priorCaptureName,"captures/unrelated.jsonl","persisted-records.plist","manifest.json"]))
        let manifestURL=repository.root.appendingPathComponent("snapshots/"+snapshot.id+".json")
        let manifestBefore=try Data(contentsOf:manifestURL)
        // A later size change in the source is not evidence for or against
        // the receipt-bound selected materialized database/capture.
        let observedFile=live.appendingPathComponent("strap-history-v18.sqlite")
        let later=Data("later local observation".utf8)
        try later.write(to:observedFile)
        repository.availableBytes={_ in dbBytes}
        let target=base.appendingPathComponent("observation-proof")
        let proof=try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,
            scratchDestination:target,includeRedactedStage:true)
        XCTAssertEqual(proof.receipt,receipt.identity)
        XCTAssertEqual(proof.innerCreatedAt,receipt.innerCreatedAt)
        XCTAssertEqual(proof.rawBytes,Int64(capture.count))
        XCTAssertEqual(proof.rawSHA256,PersistenceDiagnostics.digest(capture))
        XCTAssertEqual(proof.archived.prefixBytes,Int64(capture.count))
        XCTAssertEqual(proof.stagedDatabaseBytes,dbBytes)
        XCTAssertEqual(try Data(contentsOf:manifestURL),manifestBefore)
        XCTAssertEqual(try repository.identityStatus(receipt.identity),.matches)
        XCTAssertEqual(try Data(contentsOf:observedFile),later)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
    }

    func testPriorObservationMetadataPreservesLegacyHashedHistoryRecords() throws {
        // Pre-marker writers hashed these historical observations, but never
        // published them as materialized files. Retain their old admission.
        let live=base.appendingPathComponent("legacy-observed",isDirectory:true)
        try FileManager.default.createDirectory(at:live,withIntermediateDirectories:true)
        var observations=[PersistenceDiagnostics.FileRecord]()
        for suffix in ["","-wal","-shm"] {
            let url=live.appendingPathComponent("strap-history-v18.sqlite"+suffix)
            try Data("synthetic historical observation".utf8).write(to:url)
            observations.append(try PersistenceDiagnostics.fileRecord(url,relativePath:"source-inventory/"+url.lastPathComponent))
        }
        let (receipt,dbBytes,capture,snapshot)=try selectedPriorFixture(
            transformInnerRecords:{$0+observations},publishThroughDailyBackup:true)
        XCTAssertTrue(observations.allSatisfy{$0.sha256.utf8.count==64})
        XCTAssertFalse(snapshot.files.contains(where:{$0.path.hasPrefix("source-inventory/")}))
        repository.availableBytes={_ in dbBytes}
        let target=base.appendingPathComponent("legacy-observation-proof")
        XCTAssertEqual(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,
            scratchDestination:target).rawSHA256,PersistenceDiagnostics.digest(capture))
        XCTAssertEqual(try repository.identityStatus(receipt.identity),.matches)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
    }

    func testPriorObservationMarkerRejectsUnknownAliasMalformedAndDuplicateRecords() throws {
        typealias Record=PersistenceDiagnostics.FileRecord
        let marker=PersistenceDiagnostics.unreadLiveFileDigest
        let path="source-inventory/strap-history-v18.sqlite"
        let valid=Record(path:path,bytes:0,sha256:marker)
        let controls: [[Record]]=[
            [Record(path:path,bytes:0,sha256:marker+"!")],
            [Record(path:"source-inventory/not-a-live-db.sqlite",bytes:0,sha256:marker)],
            [Record(path:"source-inventory/nested/strap-history-v18.sqlite",bytes:0,sha256:marker)],
            [Record(path:"source-inventory/STRAP-history-v18.sqlite",bytes:0,sha256:marker)],
            [Record(path:"source-inventory/../strap-history-v18.sqlite",bytes:0,sha256:marker)],
            [Record(path:path,bytes:-1,sha256:marker)],
            [valid,valid],
            [valid,Record(path:path,bytes:1,sha256:String(repeating:"a",count:64))]
        ]
        let target=base.appendingPathComponent("invalid-observation-proof")
        for extra in controls {
            repository.availableBytes={_ in Int64.max}
            let (receipt,_,_,_)=try selectedPriorFixture(transformInnerRecords:{$0+extra})
            XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,
                scratchDestination:target,includeRedactedStage:true)) { error in
                XCTAssertEqual((error as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage,.innerManifestOrFileMap)
            }
            XCTAssertEqual(try repository.identityStatus(receipt.identity),.matches)
            XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
        }
    }

    func testPriorObservationMarkerCannotReplaceMaterializedFileOrAppearInOuterMap() throws {
        typealias Record=PersistenceDiagnostics.FileRecord
        let marker=PersistenceDiagnostics.unreadLiveFileDigest
        let path="source-inventory/strap-history-v18.sqlite"
        let target=base.appendingPathComponent("wrong-role-observation-proof")
        func expectRejected(_ receipt: DailyLocalBackup.VerifiedReceipt) {
            XCTAssertThrowsError(try repository.inspectPriorCaptureEvidence(receipt,captureName:priorCaptureName,
                scratchDestination:target,includeRedactedStage:true)) { error in
                XCTAssertEqual((error as? ChunkedBackupRepository.PriorEvidenceDiagnostic)?.stage,.innerManifestOrFileMap)
            }
            XCTAssertEqual(try repository.identityStatus(receipt.identity),.matches)
            XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath:target.path+".partial"))
        }
        for role in ["history.sqlite","captures/"+priorCaptureName,"persisted-records.plist"] {
            repository.availableBytes={_ in Int64.max}
            let (receipt,_,_,_)=try selectedPriorFixture(transformInnerRecords:{ records in
                records.map{ $0.path==role ? Record(path:$0.path,bytes:$0.bytes,sha256:marker) : $0 }
            })
            expectRejected(receipt)
        }
        // Even a valid marker on its exact producer path cannot represent a
        // copied file. This deliberately malformed synthetic publication has
        // a checksum-valid outer file at the observational name.
        let promoted=source.appendingPathComponent(path)
        try FileManager.default.createDirectory(at:promoted.deletingLastPathComponent(),withIntermediateDirectories:true)
        let content=Data("synthetic promoted observation".utf8)
        try content.write(to:promoted)
        repository.availableBytes={_ in Int64.max}
        let (receipt,_,_,snapshot)=try selectedPriorFixture(
            transformInnerRecords:{$0+[Record(path:path,bytes:content.count,sha256:marker)]},
            extraOuterPaths:[path])
        XCTAssertTrue(snapshot.files.contains(where:{$0.path==path}))
        expectRejected(receipt)
        XCTAssertEqual(try Data(contentsOf:promoted),content)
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

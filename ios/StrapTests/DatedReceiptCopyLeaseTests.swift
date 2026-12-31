import XCTest
import CryptoKit
import Darwin
@testable import Strap

/// Phase B1 native scoped source-copy tests. All inputs are disposable
/// synthetic automatic backups, never the installed app's private history.
final class DatedReceiptCopyLeaseTests: XCTestCase {
    // Keep the sole fixture database owner releasable before the disposable
    // tree is removed. A retained SQLite connection must never outlive unlink.
    private final class FixtureDatabase {
        private var value:HistoryDatabase?
        init(_ value:HistoryDatabase){self.value=value}
        var database:HistoryDatabase {
            guard let value else {preconditionFailure("Disposed synthetic database")}
            return value
        }
        func releaseBeforeUnlink()->Bool {
            weak var original=value
            value=nil
            return original==nil
        }
    }
    private struct Fixture {
        let root: URL
        let support: URL
        let documents: URL
        let suite: String
        let defaults: UserDefaults
        let databaseOwner:FixtureDatabase
        var database:HistoryDatabase {databaseOwner.database}
        let repository: ChunkedBackupRepository
        let keyStore: InMemoryBackupKeyStore
        let receipt: DailyLocalBackup.VerifiedReceipt
        let selected: ChunkedBackupRepository.Snapshot
        let originalManifest: Data
        let originalReceipt: Data
    }

    private struct Observed: Sendable {
        let manifest: Data
        let fileDigests: [String:String]
    }

    private enum FixtureFailure: Error { case mismatch }
    private final class QueryProgress:Progress,@unchecked Sendable {
        var onQuery:(()->Void)?
        init(initialUnitCount:Int64) {
            super.init(parent:nil,userInfo:nil)
            totalUnitCount=initialUnitCount
        }
        override var isCancelled:Bool {
            onQuery?()
            return super.isCancelled
        }
    }
    private final class QueryState:@unchecked Sendable {
        private let lock=NSLock()
        private var consumed=false,injected=false
        func markConsumed(){lock.lock();consumed=true;lock.unlock()}
        func markInjected(){lock.lock();injected=true;lock.unlock()}
        var didConsume:Bool {lock.lock();defer{lock.unlock()};return consumed}
        var didInject:Bool {lock.lock();defer{lock.unlock()};return injected}
    }

    private func sample(_ unix: Int) -> V18Sample {
        V18Sample(header:BandRecordHeader(version:18,flags:0,recordIndex:UInt32(unix),unix:UInt32(unix),subsecQ15:0),
            heartRate:63,rrIntervalsMS:[943,951],dynamicAccelG:0.02,
            gravityXG:nil,gravityYG:nil,gravityZG:nil,stepCounter:12,stepCadence:nil,
            activityClass:nil,skinTempC:nil,tempAux1C:nil,tempAux2C:nil,
            sleepStateByte:nil,sleepState:nil,cardiacFlags:nil,hrQualityFlags:nil,
            spo2CandidateRaw:nil,spo2CandidatePct:nil,spo2CandidateKind:.absent,
            signalQualityLogVariance:nil,psnrB:nil,psnrA:nil)
    }

    private func publish(support: URL,documents: URL,defaults: UserDefaults,repository: ChunkedBackupRepository,
                         destination: URL,outerDate: Date) throws -> DailyLocalBackup.VerifiedSnapshot {
        var result: DailyLocalBackup.VerifiedSnapshot?
        _=try PersistenceDiagnostics.write(support:support,documents:documents,
            preferenceSource:{.defaults(defaults)},destinationDirectory:destination,fullBackup:true,
            defaults:defaults,packager:{folder,manifest in
                let verified=try DailyLocalBackup.publishVerifiedSnapshot(folder:folder,manifest:manifest,
                    repository:repository,now:outerDate)
                result=verified
                return repository.root.appendingPathComponent("snapshots/"+verified.identity.id+".json")
            })
        return try XCTUnwrap(result)
    }

    private func fixture(encrypted: Bool=false,emptyRecoveryFiles:Int=0) throws -> Fixture {
        let fm=FileManager.default
        let root=fm.temporaryDirectory.appendingPathComponent("dated-lease-"+UUID().uuidString,isDirectory:true)
        let support=root.appendingPathComponent("support",isDirectory:true)
        let documents=root.appendingPathComponent("documents",isDirectory:true)
        for folder in [support,documents] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
        return try buildFixture(root:root,support:support,documents:documents,encrypted:encrypted,
            emptyRecoveryFiles:emptyRecoveryFiles)
    }

    private func buildFixture(root:URL,support:URL,documents:URL,encrypted:Bool,emptyRecoveryFiles:Int,
                              recoveryPayload:Data?=nil)throws->Fixture {
        let fm=FileManager.default
        let suite="DatedLease-"+UUID().uuidString
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(Data("[]".utf8),forKey:BandMetricsStorage.daysKey)
        var repository=ChunkedBackupRepository(root:support.appendingPathComponent("daily-backups/repository",isDirectory:true))
        let store=InMemoryBackupKeyStore()
        if encrypted {
            let manager=BackupEncryptionManager(store:store,recoveryWorkflowAvailable:true)
            _=try manager.enable(repository:repository)
            repository.keys=try XCTUnwrap(manager.keys(repositoryRoot:repository.root))
        }
        let database=try HistoryDatabase(url:support.appendingPathComponent("strap-history-v18.sqlite"))
        try database.commit([sample(100)])
        if emptyRecoveryFiles>0 || recoveryPayload != nil {
            // Deliberately zero-byte synthetic files exercise metadata/file
            // count capacity; the real producer records and hashes each.
            let vault=support.appendingPathComponent("sleep-recovery",isDirectory:true)
            try fm.createDirectory(at:vault,withIntermediateDirectories:false)
            for i in 0..<emptyRecoveryFiles {
                try Data().write(to:vault.appendingPathComponent("empty-\(i).json"))
            }
            if let recoveryPayload {
                try recoveryPayload.write(to:vault.appendingPathComponent("multi-piece.json"))
            }
        }
        let verified=try publish(support:support,documents:documents,defaults:defaults,repository:repository,
            destination:root,outerDate:Date().addingTimeInterval(-120))
        try DailyLocalBackup.recordVerified(verified,defaults:defaults)
        let receipt=try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        let selected=try XCTUnwrap(repository.snapshots().first(where:{$0.id==receipt.identity.id}))
        let originalManifest=try Data(contentsOf:repository.root.appendingPathComponent("snapshots/"+selected.id+".json"))
        let originalReceipt=try XCTUnwrap(defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey))
        XCTAssertEqual(receipt.identity.version,encrypted ? 2:1)
        return .init(root:root,support:support,documents:documents,suite:suite,defaults:defaults,databaseOwner:FixtureDatabase(database),
            repository:repository,keyStore:store,receipt:receipt,selected:selected,originalManifest:originalManifest,
            originalReceipt:originalReceipt)
    }

    private func dispose(_ f: Fixture) {
        f.defaults.removePersistentDomain(forName:f.suite)
        guard f.databaseOwner.releaseBeforeUnlink() else {
            XCTFail("Retained fixture SQLite owner; disposable files were not unlinked")
            return
        }
        try? FileManager.default.removeItem(at:f.root)
    }

    private func scopeNames(_ f: Fixture)throws->[String] {
        try FileManager.default.contentsOfDirectory(atPath:f.support.path)
            .filter{$0.hasPrefix(".dated-receipt-scope-")}
    }

    // Tests may locate their own synthetic stage; production consumers cannot.
    private func stage(_ f: Fixture)throws->(reservation:URL,copy:URL) {
        let names=try scopeNames(f)
        XCTAssertEqual(names.count,1)
        let name=try XCTUnwrap(names.first)
        XCTAssertTrue(name.hasSuffix(".partial"))
        let reservation=f.support.appendingPathComponent(name,isDirectory:true)
        let children=try FileManager.default.contentsOfDirectory(at:reservation,includingPropertiesForKeys:nil)
        XCTAssertEqual(children.count,1)
        let copy=try XCTUnwrap(children.first)
        XCTAssertTrue(copy.lastPathComponent.hasPrefix("proof-"))
        return (reservation,copy)
    }

    private func originalUnchanged(_ f: Fixture,liveUnix:[Int]=[100]) throws {
        XCTAssertEqual(try Data(contentsOf:f.repository.root.appendingPathComponent("snapshots/"+f.selected.id+".json")),
            f.originalManifest)
        XCTAssertEqual(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey),f.originalReceipt)
        XCTAssertEqual(try f.repository.verifyAndIdentify(f.selected.id),f.receipt.identity)
        XCTAssertEqual(try f.database.samples(from:0,through:1000).map(\.unix),liveUnix)
    }

    // Native capability control uses only empty files outside the copy
    // operation. A platform lacking these observed metadata APIs may skip
    // positive scope tests *before* any operation; later failures never skip.
    private func actualProtectionProbe(_ f:Fixture)throws->(supported:Bool,stage:String) {
        let fm=FileManager.default
        let root=f.root.appendingPathComponent("empty-protection-probe-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:root)}
        let file=root.appendingPathComponent("empty")
        guard fm.createFile(atPath:file.path,contents:Data()) else {throw FixtureFailure.mismatch}
        var stage="directory.exclusionSet"
        do {
            for (kind,url) in [("directory",root),("file",file)] {
                var fresh=URL(fileURLWithPath:url.path)
                var values=URLResourceValues();values.isExcludedFromBackup=true
                stage=kind+".exclusionSet"
                try fresh.setResourceValues(values)
                stage=kind+".protectionSet"
                try fm.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
                stage=kind+".protectionRead"
                let attributes=try fm.attributesOfItem(atPath:url.path)
                let protection=attributes[.protectionKey]
                stage=kind+".exclusionRead"
                let readback=try URL(fileURLWithPath:url.path).resourceValues(forKeys:[.isExcludedFromBackupKey])
                guard (protection as? FileProtectionType)==FileProtectionType.complete
                        || (protection as? String)==FileProtectionType.complete.rawValue
                else {return (false,kind+".protectionMismatch")}
                guard readback.isExcludedFromBackup==true else {return (false,kind+".exclusionMismatch")}
            }
            return (true,"supported")
        } catch {return (false,stage)}
    }
    private func actualProtectionCapability(_ f: Fixture) throws -> Bool {
        try actualProtectionProbe(f).supported
    }
    private func requireActualProtectionCapability(_ f: Fixture) throws {
        let probe=try actualProtectionProbe(f)
        guard probe.supported else {
            throw XCTSkip("Empty native metadata probe cannot establish complete protection/exclusion; physical iPhone acceptance remains required. Stage: "+probe.stage)
        }
    }

    func testRecordedScopedCopyUsesRealProducerAndOnlyDatedGeneration() async throws {
        for encrypted in [false,true] {
            let f=try fixture(encrypted:encrypted)
            defer {dispose(f)}
            try requireActualProtectionCapability(f)
            let storeBefore=f.keyStore.key
            try f.database.commit([sample(200)])
            let later=try publish(support:f.support,documents:f.documents,defaults:f.defaults,repository:f.repository,
                destination:f.root,outerDate:Date())
            XCTAssertNotEqual(later.identity.id,f.receipt.identity.id)
            let actor=DailyLocalBackup()
            do {
                _=try await actor.withRecordedPriorFullCopy(expectedReceipt:f.receipt,confirmedPrivateDatedInspection:false,
                    supportDirectory:f.support,isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init(),
                    consume:{_ in true})
                XCTFail("Private dated inspection requires explicit consent")
            } catch {}
            XCTAssertTrue(try scopeNames(f).isEmpty)
            if encrypted {
                let absent=InMemoryBackupKeyStore()
                do {
                    _=try await actor.withRecordedPriorFullCopy(expectedReceipt:f.receipt,confirmedPrivateDatedInspection:true,
                        supportDirectory:f.support,isolatedDefaultsSuite:f.suite,keyStore:absent,cancellation:.init(),
                        consume:{_ in true})
                    XCTFail("Missing existing key cannot authorize a copy")
                } catch {}
                XCTAssertNil(absent.key)
                XCTAssertTrue(try scopeNames(f).isEmpty)
            }
            let result: Observed = try await actor.withRecordedPriorFullCopy(expectedReceipt:f.receipt,
                    confirmedPrivateDatedInspection:true,supportDirectory:f.support,
                    isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init()){
                    lease in
                    var manifest=Data(),digests=[String:String]()
                    for entry in try lease.fileEntries() {
                        var hash=SHA256(),count:Int64=0
                        try lease.forEachVerifiedChunk(entry.path){ bytes in
                            count+=Int64(bytes.count);hash.update(data:bytes)
                            if entry.path=="manifest.json"{manifest.append(bytes)}
                        }
                        let digest=hash.finalize().map{String(format:"%02x",$0)}.joined()
                        guard count==entry.bytes,digest==entry.sha256 else {throw FixtureFailure.mismatch}
                        digests[entry.path]=digest
                    }
                    return .init(manifest:manifest,fileDigests:digests)
                }
            XCTAssertEqual(result.fileDigests,Dictionary(uniqueKeysWithValues:f.selected.files.map{($0.path,$0.sha256)}))
            let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
            let manifest=try decoder.decode(PersistenceDiagnostics.Manifest.self,from:result.manifest)
            XCTAssertEqual(manifest.createdAt,f.receipt.innerCreatedAt)
            XCTAssertEqual(manifest.database?.rows,1)
            XCTAssertEqual(manifest.database?.oldestUnix,100)
            XCTAssertEqual(manifest.database?.latestUnix,100)
            XCTAssertTrue(manifest.files.contains(where:{
                $0.path=="source-inventory/strap-history-v18.sqlite" && $0.sha256==PersistenceDiagnostics.unreadLiveFileDigest
            }))
            XCTAssertFalse(result.fileDigests.keys.contains(where:{$0.hasPrefix("source-inventory/")}))
            XCTAssertTrue(try scopeNames(f).isEmpty)
            XCTAssertEqual(f.keyStore.key,storeBefore)
            XCTAssertEqual(try f.repository.verifyAndIdentify(later.identity.id),later.identity)
            try originalUnchanged(f,liveUnix:[100,200])
        }
    }

    func testDatedProtectionDenialNeverInvokesConsumerOrLeavesPlaintext() throws {
        let f=try fixture();defer {dispose(f)}
        var repository=f.repository
        repository.denyDatedCopyProtectionForTesting=true
        var entered=false
        XCTAssertThrowsError(try repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt},consume:{_ in
                entered=true
                return true
            })) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.protectionUnavailable)
            }
        XCTAssertFalse(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testUnavailableNativeProtectionStopsBeforeConsumer() throws {
        let f=try fixture();defer {dispose(f)}
        guard try !actualProtectionCapability(f) else {throw XCTSkip("Native metadata capability available; deny-only controls cover refusal.")}
        var entered=false
        XCTAssertThrowsError(try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt},consume:{_ in
                entered=true;return true
            })) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.protectionUnavailable)
            }
        XCTAssertFalse(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testDenyAtFirstEmptyFileCannotPermitPlaintextWrites() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var repository=f.repository
        repository.denyDatedFileProtectionForTesting=true
        var entered=false,periodicCapacityCalls=0
        repository.availableBytes={_ in periodicCapacityCalls+=1;return Int64.max}
        XCTAssertThrowsError(try repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt},consume:{_ in
                entered=true;return true
            })) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.protectionUnavailable)
            }
        // Refusal at empty-file protection must precede the first payload's
        // periodic capacity/write callback, not only the consumer.
        XCTAssertEqual(periodicCapacityCalls,1)
        XCTAssertFalse(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testLowCapacityAndCancellationBeforeScopeCreateNoPrivateCopy() throws {
        let f=try fixture();defer {dispose(f)}
        var repository=f.repository
        repository.availableBytes={_ in 0}
        XCTAssertThrowsError(try repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt},consume:{_ in true})) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.insufficientSpace)
            }
        let token=ChunkedBackupRepository.ReceiptProofCancellation();token.cancel()
        XCTAssertThrowsError(try repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:token,progress:nil,currentReceipt:{f.receipt},consume:{_ in true})) {
                XCTAssertTrue($0 is CancellationError)
            }
        let progress=Progress(totalUnitCount:0);progress.cancel()
        XCTAssertThrowsError(try repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:progress,currentReceipt:{f.receipt},consume:{_ in true})) {
                XCTAssertTrue($0 is CancellationError)
            }
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testPeriodicCapacityAndBothCancellationSourcesStopOwnedCopy() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        for mode in 0..<3 {
            var checks=0
            let token=ChunkedBackupRepository.ReceiptProofCancellation()
            let progress=Progress(totalUnitCount:0)
            var repository=f.repository
            repository.availableBytes={_ in
                checks+=1
                if checks>1 {
                    if mode==0 {return 0}
                    if mode==1 {token.cancel()} else {progress.cancel()}
                }
                return Int64.max
            }
            do {
                _=try repository.withDatedReceiptCopy(f.receipt,support:f.support,
                    cancellation:token,progress:progress,currentReceipt:{f.receipt},consume:{_ in
                        XCTFail("Stopped staging must not reach consumer")
                        return true
                    })
                XCTFail("Periodic capacity/cancellation must stop")
            } catch {
                if mode==0 {XCTAssertEqual(error as? ChunkedBackupRepository.DatedCopyFailure,.insufficientSpace)}
                else {XCTAssertTrue(error is CancellationError)}
            }
            XCTAssertGreaterThanOrEqual(checks,2)
            XCTAssertTrue(try scopeNames(f).isEmpty)
            try originalUnchanged(f)
        }
    }

    func testZeroByteFileAndDirectoryWorkSamplesCapacityBeforeAllEntries() throws {
        let f=try fixture(emptyRecoveryFiles:80);defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let empties=f.selected.files.filter{$0.path.hasPrefix("sleep-recovery/") && $0.bytes==0}
        XCTAssertEqual(empties.count,80)
        XCTAssertLessThan(f.selected.files.reduce(Int64(0)){$0+$1.bytes},16*1024*1024)
        var partialCount:Int?,entered=false
        var repository=f.repository
        repository.availableBytes={_ in
            // The actual producer yielded many zero-byte files. Byte-only
            // capacity polling would miss this partial metadata inventory.
            if let scopes=try? self.scopeNames(f),scopes.count==1,
               let scope=try? self.stage(f).copy,
               let names=try? FileManager.default.contentsOfDirectory(atPath:scope.appendingPathComponent("sleep-recovery").path),
               !names.isEmpty,names.count<empties.count {
                partialCount=names.count
                return 0
            }
            return Int64.max
        }
        XCTAssertThrowsError(try repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt},consume:{_ in entered=true;return true})) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.insufficientSpace)
            }
        XCTAssertFalse(entered)
        let count=try XCTUnwrap(partialCount)
        XCTAssertGreaterThan(count,0);XCTAssertLessThan(count,80)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testDatedMetadataBudgetRejectsExpandedBytesAncestorCountAndCancellation() throws {
        func snapshot(_ paths:[String])->ChunkedBackupRepository.Snapshot {
            .init(version:1,id:"synthetic-metadata",createdAt:Date(),files:paths.map{
                .init(path:$0,bytes:0,sha256:String(repeating:"0",count:64),chunks:[])
            })
        }
        let normal=snapshot(["history.sqlite","manifest.json","persisted-records.plist","captures/a/b.bin"])
        XCTAssertNoThrow(try ChunkedBackupRepository.validateDatedPathBudget(normal,cancelled:{false}))
        // Each individual path is below both per-path limits. Repeated
        // expanded prefixes exceed the cumulative byte budget.
        let deep=Array(repeating:"abcdefghij",count:110).joined(separator:"/")
        let expanded=snapshot((0..<400).map{"captures/"+deep+"/\($0).bin"})
        XCTAssertThrowsError(try ChunkedBackupRepository.validateDatedPathBudget(expanded,cancelled:{false})) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.invalidContext)
        }
        // Short paths stay under the cumulative byte cap but exceed 200,000
        // ancestor visits; no dictionary expansion is attempted.
        let many=snapshot((0..<67_000).map{"captures/a/b/\($0).bin"})
        XCTAssertThrowsError(try ChunkedBackupRepository.validateDatedPathBudget(many,cancelled:{false})) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.invalidContext)
        }
        var polls=0
        XCTAssertThrowsError(try ChunkedBackupRepository.validateDatedPathBudget(expanded,cancelled:{
            polls+=1;return polls>10
        })) {XCTAssertTrue($0 is CancellationError)}
    }

    func testActualAncestorScopedProtectionAndRevokedEscapedView() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var repository=f.repository
        repository.denyReceiptScratchAscentAboveParentForTesting=true
        var escaped:ChunkedBackupRepository.DatedReceiptCopyLease?
        _=try repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){ lease in
                escaped=lease
                let privateScope=try self.stage(f)
                let paths=[privateScope.reservation,privateScope.copy]
                    + (try lease.fileEntries().map{privateScope.copy.appendingPathComponent($0.path)})
                for url in paths {
                    let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
                    let protection=attrs[.protectionKey]
                    XCTAssertTrue((protection as? FileProtectionType)==FileProtectionType.complete
                        || (protection as? String)==FileProtectionType.complete.rawValue)
                    let fresh=URL(fileURLWithPath:url.path)
                    XCTAssertEqual(try fresh.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup,true)
                }
                var count=0
                try lease.forEachVerifiedChunk("history.sqlite"){count+=$0.count}
                XCTAssertGreaterThanOrEqual(count,512)
                return true
            }
        XCTAssertTrue(try scopeNames(f).isEmpty)
        let revoked=try XCTUnwrap(escaped)
        XCTAssertThrowsError(try revoked.fileEntries())
        XCTAssertThrowsError(try revoked.forEachVerifiedChunk("history.sqlite"){_ in XCTFail("Revoked scope read")})
        try originalUnchanged(f)
    }

    func testConsumerReplacementSameBytesCannotReblessNewInode() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var replaced:URL?,displaced:URL?,original=Data()
        do {
            _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){ lease in
                // The caller has no production path accessor. Only this test
                // knows its own unique synthetic scope and injects replacement.
                _=try lease.fileEntries()
                let owned=try self.stage(f).copy.appendingPathComponent("history.sqlite")
                let moved=owned.deletingLastPathComponent().appendingPathComponent("displaced-synthetic.sqlite")
                original=try Data(contentsOf:owned)
                try FileManager.default.moveItem(at:owned,to:moved)
                try original.write(to:owned)
                replaced=owned;displaced=moved
                return true
            }
            XCTFail("Same bytes at a different inode cannot qualify")
        } catch {}
        // The descriptor ownership cleanup must never remove either unknown
        // replacement name or an original node at an unproved new name.
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(replaced)),original)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(displaced)),original)
        try originalUnchanged(f)
    }

    func testSameInodeMutateRestoreBeforeFirstObservationCannotReblessOrCleanup() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var calls=0,entered=false,injectedError:Error?,altered:URL?,original=Data()
        XCTAssertThrowsError(try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{
                calls+=1
                if calls==2 {
                    do {
                        // Receipt callback occurs after the original writer
                        // closed, but BEFORE its first all-file observation.
                        let file=try self.stage(f).copy.appendingPathComponent("history.sqlite")
                        original=try Data(contentsOf:file)
                        let first=try XCTUnwrap(original.first)
                        var old=stat(),changed=stat()
                        guard lstat(file.path,&old)==0 else {throw FixtureFailure.mismatch}
                        let fd=try FileHandle(forWritingTo:file)
                        defer {try? fd.close()}
                        try fd.write(contentsOf:Data([first ^ 0xff]))
                        try fd.seek(toOffset:0)
                        try fd.write(contentsOf:Data([first]))
                        try fd.synchronize();try fd.close()
                        // Restore the exact original timestamps as well as
                        // bytes; ctime must still reveal the foreign write.
                        let times=[old.st_atimespec,old.st_mtimespec]
                        guard times.withUnsafeBufferPointer({ ts in
                            file.path.withCString{utimensat(AT_FDCWD,$0,ts.baseAddress,0)}
                        })==0,lstat(file.path,&changed)==0 else {throw FixtureFailure.mismatch}
                        XCTAssertEqual(changed.st_dev,old.st_dev)
                        XCTAssertEqual(changed.st_ino,old.st_ino)
                        XCTAssertEqual(changed.st_size,old.st_size)
                        XCTAssertEqual(changed.st_mtimespec.tv_sec,old.st_mtimespec.tv_sec)
                        XCTAssertEqual(changed.st_mtimespec.tv_nsec,old.st_mtimespec.tv_nsec)
                        XCTAssertTrue(changed.st_ctimespec.tv_sec != old.st_ctimespec.tv_sec
                            || changed.st_ctimespec.tv_nsec != old.st_ctimespec.tv_nsec)
                        XCTAssertEqual(try Data(contentsOf:file),original)
                        altered=file
                    } catch {injectedError=error}
                }
                return f.receipt
            },consume:{_ in entered=true;return true})) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.scopeUnavailable)
            }
        XCTAssertNil(injectedError)
        XCTAssertEqual(calls,2)
        XCTAssertFalse(entered)
        // Unknown altered stamp is retained even though the original inode,
        // size, mtime and bytes have all been restored.
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(altered)),original)
        try originalUnchanged(f)
    }

    func testProtectionChangedByConsumerFailsAndRetainsAnyChangedStamp() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var changed=false,altered:URL?,stampChanged=false,original=Data()
        do {
            _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){_ in
                    var file=try self.stage(f).copy.appendingPathComponent("history.sqlite")
                    original=try Data(contentsOf:file)
                    var old=stat(),after=stat()
                    guard lstat(file.path,&old)==0 else {throw FixtureFailure.mismatch}
                    var values=URLResourceValues();values.isExcludedFromBackup=false
                    try file.setResourceValues(values)
                    let fresh=URL(fileURLWithPath:file.path)
                    XCTAssertEqual(try fresh.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup,false)
                    guard lstat(file.path,&after)==0 else {throw FixtureFailure.mismatch}
                    stampChanged=old.st_dev != after.st_dev || old.st_ino != after.st_ino || old.st_size != after.st_size
                        || old.st_mtimespec.tv_sec != after.st_mtimespec.tv_sec || old.st_mtimespec.tv_nsec != after.st_mtimespec.tv_nsec
                        || old.st_ctimespec.tv_sec != after.st_ctimespec.tv_sec || old.st_ctimespec.tv_nsec != after.st_ctimespec.tv_nsec
                        || old.st_nlink != after.st_nlink
                    altered=file;changed=true
                    return true
                }
            XCTFail("Changed protection cannot authorize a completed scope")
        } catch {}
        XCTAssertTrue(changed)
        // Attribute changes that alter the full stamp revoke cleanup
        // authority; identical stamp still permits exact owned-file cleanup.
        if stampChanged {
            XCTAssertEqual(try Data(contentsOf:XCTUnwrap(altered)),original)
        } else {
            XCTAssertTrue(try scopeNames(f).isEmpty)
        }
        try originalUnchanged(f)
    }

    func testReplacedReservationRemainsUnownedAndCannotBeCleaned() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let sentinelData=Data("unrelated replacement".utf8)
        let displaced=f.support.appendingPathComponent("displaced-synthetic-reservation",isDirectory:true)
        var replacementSentinel:URL?
        do {
            _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){_ in
                    let old=try self.stage(f).reservation
                    try FileManager.default.moveItem(at:old,to:displaced)
                    try FileManager.default.createDirectory(at:old,withIntermediateDirectories:false)
                    let sentinel=old.appendingPathComponent("unowned")
                    try sentinelData.write(to:sentinel)
                    replacementSentinel=sentinel
                    return true
                }
            XCTFail("A replaced reservation cannot qualify")
        } catch {}
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(replacementSentinel)),sentinelData)
        XCTAssertTrue(FileManager.default.fileExists(atPath:displaced.path))
        try originalUnchanged(f)
    }

    func testReentrantReadCannotBeCaughtIntoSuccessfulLease() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var entered=false
        do {
            _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){ lease in
                    entered=true
                    do {
                        try lease.forEachVerifiedChunk("history.sqlite"){_ in
                            XCTAssertThrowsError(try lease.forEachVerifiedChunk("manifest.json"){_ in
                                XCTFail("No reentrant read")
                            })
                        }
                    } catch {}
                    return true
                }
            XCTFail("A rejected reentrant read must leave the scope held")
        } catch {}
        XCTAssertTrue(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testCancellationDuringConsumerCannotBeCaughtIntoSuccess() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        var entered=false
        do {
            _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:token,progress:nil,currentReceipt:{f.receipt}){ lease in
                entered=true
                do {try lease.forEachVerifiedChunk("history.sqlite"){_ in token.cancel()}}
                catch {}
                // A callback ignoring its canceled read cannot return a
                // successfully completed scope.
                return true
            }
            XCTFail("Consumer cancellation cannot be swallowed")
        } catch {}
        XCTAssertTrue(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testLastOverridableProgressGetterMutationFailsBeforeTerminalProof() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        // The same small real producer fixture, once normally, establishes
        // the actual number of queries to this overridable getter.
        var last=0
        let baseline=QueryProgress(initialUnitCount:0)
        baseline.onQuery={last+=1}
        _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:baseline,currentReceipt:{f.receipt},consume:{_ in true})
        baseline.onQuery=nil
        XCTAssertGreaterThan(last,0);XCTAssertTrue(try scopeNames(f).isEmpty)
        let source=f.repository.root.appendingPathComponent("snapshots/"+f.selected.id+".json")
        var foreign=f.originalManifest
        foreign[foreign.startIndex]^=0x01
        var query=0,injected=false,afterConsumer=false,injectionError:Error?
        let progress=QueryProgress(initialUnitCount:0)
        progress.onQuery={
            query+=1
            if query==last {
                do {
                    // Old code queried Progress even after exact cleanup and
                    // the final source manifest check. The last permitted
                    // query must instead occur before the complete terminal
                    // proof, while its original private scope is still held.
                    XCTAssertTrue(afterConsumer)
                    XCTAssertFalse(try self.scopeNames(f).isEmpty)
                    try foreign.write(to:source)
                    injected=true
                } catch {injectionError=error}
            }
        }
        defer {progress.onQuery=nil;try? f.originalManifest.write(to:source)}
        XCTAssertThrowsError(try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
            cancellation:.init(),progress:progress,currentReceipt:{f.receipt},consume:{_ in
                afterConsumer=true;return true
            }))
        XCTAssertTrue(injected);XCTAssertNil(injectionError);XCTAssertEqual(query,last)
        // The synthetic adversary changed the manifest; the operation must
        // neither accept nor rewrite/repair that changed source.
        XCTAssertEqual(try Data(contentsOf:source),foreign)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try f.originalManifest.write(to:source)
        try originalUnchanged(f)
    }

    func testActorNeverQueriesOverridableProgressAfterOwnedScopeCleanup() async throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let state=QueryState(),progress=QueryProgress(initialUnitCount:0)
        let source=f.repository.root.appendingPathComponent("snapshots/"+f.selected.id+".json")
        var corrupted=f.originalManifest
        corrupted[corrupted.startIndex]^=0x01
        let foreign=corrupted
        progress.onQuery={
            // This synthetic adversary only acts after the consumer has
            // returned AND its private scope has vanished. An actor-level
            // post-return Progress getter is just as unsafe as a repository
            // getter after cleanup. No such query may occur.
            if state.didConsume,(try? self.scopeNames(f).isEmpty)==true {
                state.markInjected()
                try? foreign.write(to:source)
            }
        }
        defer {progress.onQuery=nil;try? f.originalManifest.write(to:source)}
        let actor=DailyLocalBackup()
        let result:Bool=try await actor.withRecordedPriorFullCopy(expectedReceipt:f.receipt,
            confirmedPrivateDatedInspection:true,supportDirectory:f.support,
            isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init(),progress:progress,
            consume:{_ in state.markConsumed();return true})
        XCTAssertTrue(result);XCTAssertTrue(state.didConsume);XCTAssertFalse(state.didInject)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testChangedReceiptAtConsumerBoundaryFailsWithoutPublishing() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var observed=f.receipt
        let other=DailyLocalBackup.VerifiedReceipt(version:1,identity:f.receipt.identity,
            innerCreatedAt:f.receipt.innerCreatedAt.addingTimeInterval(-1),verifiedAt:f.receipt.verifiedAt)
        var entered=false
        do {
            _=try f.repository.withDatedReceiptCopy(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{observed}){_ in
                    entered=true
                    observed=other
                    return true
                }
            XCTFail("Receipt change cannot mint a result")
        } catch {
            XCTAssertEqual(error as? ChunkedBackupRepository.DatedCopyFailure,.invalidContext)
        }
        XCTAssertTrue(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    // MARK: - Dated-only integrated local archive backend

    private func datedPending(_ f:Fixture)->URL {
        f.support.appendingPathComponent("dated-prior-export-pending-v1",isDirectory:true)
    }
    private func datedReservation(_ f:Fixture)->URL {
        f.support.appendingPathComponent("dated-prior-export-pending-v1.partial",isDirectory:true)
    }
    private func datedArchiveStage(_ f:Fixture)throws->URL? {
        let reservation=datedReservation(f)
        guard FileManager.default.fileExists(atPath:reservation.path) else {return nil}
        let children=try FileManager.default.contentsOfDirectory(at:reservation,includingPropertiesForKeys:nil)
        guard children.count==1,let stage=children.first,stage.lastPathComponent.hasPrefix("proof-")
        else {return nil}
        return stage
    }
    private func stageAfterSourceCleanup(_ f:Fixture)throws->URL? {
        guard try scopeNames(f).isEmpty,let stage=try datedArchiveStage(f),
              FileManager.default.fileExists(atPath:stage.appendingPathComponent("archive.zip.partial").path)
        else {return nil}
        return stage
    }
    private func assertNoDatedOutput(_ f:Fixture,file:StaticString=#filePath,line:UInt=#line)throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath:datedPending(f).path),file:file,line:line)
        XCTAssertFalse(FileManager.default.fileExists(atPath:datedReservation(f).path),file:file,line:line)
        XCTAssertTrue(try scopeNames(f).isEmpty,file:file,line:line)
    }

    func testActualV1V2ProducerDatedArchiveReconstructsOnlyOldRowsInDisposablePreview() async throws {
        for encrypted in [false,true] {
            let f=try fixture(encrypted:encrypted);defer {dispose(f)}
            try requireActualProtectionCapability(f)
            let originalKey=f.keyStore.key
            // The earlier real automatic snapshot remains the sole recorded
            // receipt. The actual live source is newer and must not be
            // taken as if it belonged to that older dated archive.
            try f.database.commit([sample(200)])
            let legacy=f.support.appendingPathComponent("portable-backup-pending",isDirectory:true)
            try FileManager.default.createDirectory(at:legacy,withIntermediateDirectories:false)
            let legacyMarker=legacy.appendingPathComponent("unrelated-legacy-job")
            let sentinel=Data("existing separate pending".utf8);try sentinel.write(to:legacyMarker)
            let actor=DailyLocalBackup()
            do {
                _=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                    confirmedOlderPlaintextExport:false,supportDirectory:f.support,
                    isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
                XCTFail("Explicit dated plaintext consent required")
            } catch {}
            try assertNoDatedOutput(f)
            if encrypted {
                let missing=InMemoryBackupKeyStore()
                do {
                    _=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                        confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                        isolatedDefaultsSuite:f.suite,keyStore:missing,cancellation:.init())
                    XCTFail("Existing key required; never mint a replacement")
                } catch {}
                XCTAssertNil(missing.key);try assertNoDatedOutput(f)
            }
            let result=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
            XCTAssertEqual(result.capturedAt,f.receipt.capturedAt)
            XCTAssertEqual(result.sourceVerifiedAt,f.receipt.verifiedAt)
            XCTAssertEqual(result.archiveURL,datedPending(f).appendingPathComponent("archive.zip"))
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:datedPending(f).path)),
                ["archive.zip","dated-origin.json"])
            XCTAssertFalse(FileManager.default.fileExists(atPath:datedReservation(f).path))
            XCTAssertTrue(try scopeNames(f).isEmpty)
            for url in [datedPending(f),result.archiveURL,datedPending(f).appendingPathComponent("dated-origin.json")] {
                let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
                XCTAssertTrue((attrs[.protectionKey] as? FileProtectionType)==FileProtectionType.complete
                    || (attrs[.protectionKey] as? String)==FileProtectionType.complete.rawValue)
                XCTAssertEqual(try URL(fileURLWithPath:url.path).resourceValues(
                    forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup,true)
            }
            let archiveRecord=try PersistenceDiagnostics.fileRecord(result.archiveURL,relativePath:"archive.zip")
            XCTAssertEqual(UInt64(archiveRecord.bytes),result.archiveBytes)
            XCTAssertEqual(archiveRecord.sha256,result.sha256)
            let markerURL=datedPending(f).appendingPathComponent("dated-origin.json")
            let marker=try Data(contentsOf:markerURL)
            let object=try XCTUnwrap(JSONSerialization.jsonObject(with:marker) as? [String:Any])
            XCTAssertEqual(object["version"] as? Int,1)
            XCTAssertEqual(object["archiveSHA256"] as? String,result.sha256)
            XCTAssertEqual((object["archiveBytes"] as? NSNumber)?.uint64Value,result.archiveBytes)
            let preview=try StrapBackup.inspect(result.archiveURL)
            defer {StrapBackup.discard(preview)}
            XCTAssertTrue(preview.isDisposable)
            XCTAssertEqual(preview.manifest.createdAt,f.receipt.innerCreatedAt)
            XCTAssertEqual(preview.manifest.database?.rows,1)
            XCTAssertTrue(preview.manifest.files.contains(where:{
                $0.path=="source-inventory/strap-history-v18.sqlite"
                    && $0.sha256==PersistenceDiagnostics.unreadLiveFileDigest
            }))
            XCTAssertFalse(FileManager.default.fileExists(atPath:preview.folder.appendingPathComponent("source-inventory").path))
            for entry in f.selected.files {
                let actual=try PersistenceDiagnostics.fileRecord(preview.folder.appendingPathComponent(entry.path),relativePath:entry.path)
                XCTAssertEqual(Int64(actual.bytes),entry.bytes);XCTAssertEqual(actual.sha256,entry.sha256)
            }
            let old=try HistoryDatabase(url:preview.folder.appendingPathComponent("history.sqlite"),readOnly:true)
            XCTAssertEqual(try old.samples(from:0,through:1000).map(\.unix),[100])
            // No legacy or prior dated pending replacement, no fresh
            // receipt, no current/live source mutation, no new key.
            do {
                _=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                    confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                    isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
                XCTFail("Existing dated pending cannot be overwritten or resumed")
            } catch {}
            XCTAssertEqual(try Data(contentsOf:markerURL),marker)
            XCTAssertEqual(try PersistenceDiagnostics.fileRecord(result.archiveURL,relativePath:"archive.zip").sha256,result.sha256)
            XCTAssertEqual(try Data(contentsOf:legacyMarker),sentinel)
            XCTAssertEqual(f.keyStore.key,originalKey)
            try originalUnchanged(f,liveUnix:[100,200])
        }
    }

    func testDatedArchiveUnknownOccupiedRootOrReservationNeverAdoptedOrDeleted() throws {
        for reservation in [false,true] {
            let f=try fixture();defer {dispose(f)}
            let root=reservation ? datedReservation(f):datedPending(f)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
            let sentinel=root.appendingPathComponent("foreign")
            let bytes=Data("unknown prior pending".utf8);try bytes.write(to:sentinel)
            XCTAssertThrowsError(try f.repository.prepareDatedPriorArchive(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}))
            XCTAssertEqual(try Data(contentsOf:sentinel),bytes)
            XCTAssertTrue(try scopeNames(f).isEmpty)
            try originalUnchanged(f)
        }
    }

    func testDatedArchiveMemoryDenialBeforeAnySourceOrOutputReservation() throws {
        let f=try fixture();defer {dispose(f)}
        var repository=f.repository
        repository.denyDatedArchiveMemoryForTesting=true
        XCTAssertThrowsError(try repository.prepareDatedPriorArchive(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt})) {
                XCTAssertTrue($0 is PersistenceDiagnostics.Failure)
            }
        try assertNoDatedOutput(f)
        try originalUnchanged(f)
    }

    func testDatedArchiveOutputOnlyProtectionDenialsRetainOriginalAndNoPlaintext() throws {
        for denyFile in [false,true] {
            let f=try fixture();defer {dispose(f)}
            try requireActualProtectionCapability(f)
            var repository=f.repository
            repository.denyDatedArchiveProtectionForTesting = !denyFile
            repository.denyDatedArchiveFileProtectionForTesting = denyFile
            XCTAssertThrowsError(try repository.prepareDatedPriorArchive(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt})) {
                    XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.protectionUnavailable)
                }
            try assertNoDatedOutput(f)
            try originalUnchanged(f)
        }
    }

    func testDatedArchiveLowSpaceAndBothCancelLatchesCleanProvenPartialOnly() throws {
        for mode in 0..<3 {
            let f=try fixture();defer {dispose(f)}
            try requireActualProtectionCapability(f)
            var repository=f.repository,triggered=false
            let token=ChunkedBackupRepository.ReceiptProofCancellation()
            let progress=Progress(totalUnitCount:0)
            repository.availableBytes={_ in
                if let stage=try? self.datedArchiveStage(f),
                   let attrs=try? FileManager.default.attributesOfItem(atPath:stage.appendingPathComponent("archive.zip.partial").path),
                   let bytes=(attrs[.size] as? NSNumber)?.int64Value,bytes>0 {
                    triggered=true
                    if mode==0{return 0}
                    if mode==1{token.cancel()}else{progress.cancel()}
                }
                return Int64.max
            }
            XCTAssertThrowsError(try repository.prepareDatedPriorArchive(f.receipt,support:f.support,
                cancellation:token,progress:progress,currentReceipt:{f.receipt})) {
                    if mode==0 {XCTAssertEqual($0 as? DatedPortableZIP32.Failure,.insufficientSpace)}
                    else {XCTAssertTrue($0 is CancellationError)}
                }
            XCTAssertTrue(triggered)
            // Ordinary cancel/low capacity after real successful writes
            // retains exact transition stamps and cleans just this partial.
            try assertNoDatedOutput(f)
            try originalUnchanged(f)
        }
    }

    func testDatedArchiveOuterSharedLockActuallyRemainsHeldAfterSourceCleanup() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var checked=false,probeError:Error?
        let result=try f.repository.prepareDatedPriorArchive(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{
                do {
                    if !checked,try self.stageAfterSourceCleanup(f) != nil {
                        let lock=f.repository.root.appendingPathComponent(".lock")
                        let fd=open(lock.path,O_RDWR|O_NOFOLLOW)
                        guard fd>=0 else {throw FixtureFailure.mismatch}
                        defer {close(fd)}
                        let probe=flock(fd,LOCK_EX|LOCK_NB)
                        let code=errno
                        if probe==0 {_ = flock(fd,LOCK_UN)}
                        XCTAssertEqual(probe,-1,"Separate exclusive writer must not enter between source cleanup and output proof")
                        XCTAssertTrue(code==EWOULDBLOCK || code==EAGAIN)
                        checked=true
                    }
                } catch {probeError=error}
                return f.receipt
            })
        XCTAssertTrue(checked);XCTAssertNil(probeError)
        XCTAssertTrue(FileManager.default.fileExists(atPath:result.archiveURL.path))
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testDatedArchiveReceiptSourceChangeOrCancelAfterSourceCleanupFailsClosed() throws {
        for mode in 0..<3 {
            let f=try fixture();defer {dispose(f)}
            try requireActualProtectionCapability(f)
            let token=ChunkedBackupRepository.ReceiptProofCancellation()
            let source=f.repository.root.appendingPathComponent("snapshots/"+f.selected.id+".json")
            var mutated=f.originalManifest;mutated[mutated.startIndex]^=1
            let other=DailyLocalBackup.VerifiedReceipt(version:1,identity:f.receipt.identity,
                innerCreatedAt:f.receipt.innerCreatedAt.addingTimeInterval(-1),verifiedAt:f.receipt.verifiedAt)
            var triggered=false,injectedError:Error?
            defer {try? f.originalManifest.write(to:source)}
            XCTAssertThrowsError(try f.repository.prepareDatedPriorArchive(f.receipt,support:f.support,
                cancellation:token,progress:nil,currentReceipt:{
                    do {
                        if !triggered,try self.stageAfterSourceCleanup(f) != nil {
                            triggered=true
                            if mode==0{return other}
                            if mode==1{try mutated.write(to:source)}
                            if mode==2{token.cancel()}
                        }
                    } catch {injectedError=error}
                    return f.receipt
                }))
            XCTAssertTrue(triggered);XCTAssertNil(injectedError)
            try assertNoDatedOutput(f)
            if mode==1 {
                XCTAssertEqual(try Data(contentsOf:source),mutated)
                try f.originalManifest.write(to:source)
            }
            try originalUnchanged(f)
        }
    }

    func testDatedArchiveOriginalOutputReplacementOrOccupiedFinalAfterSourceCleanupIsNeverBlessedOrRemoved() throws {
        for replace in [false,true] {
            let f=try fixture();defer {dispose(f)}
            try requireActualProtectionCapability(f)
            let sentinel=Data("foreign dated artifact".utf8)
            var foreign:URL?,displaced:URL?,original=Data(),injectedError:Error?
            XCTAssertThrowsError(try f.repository.prepareDatedPriorArchive(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{
                    do {
                        if foreign==nil,let stage=try self.stageAfterSourceCleanup(f) {
                            let partial=stage.appendingPathComponent("archive.zip.partial")
                            if replace {
                                let old=stage.appendingPathComponent("displaced-owned-synthetic")
                                original=try Data(contentsOf:partial)
                                try FileManager.default.moveItem(at:partial,to:old)
                                try sentinel.write(to:partial)
                                displaced=old;foreign=partial
                            } else {
                                let occupied=stage.appendingPathComponent("archive.zip")
                                try sentinel.write(to:occupied);foreign=occupied
                            }
                        }
                    } catch {injectedError=error}
                    return f.receipt
                }))
            XCTAssertNil(injectedError)
            XCTAssertEqual(try Data(contentsOf:XCTUnwrap(foreign)),sentinel)
            if replace {XCTAssertEqual(try Data(contentsOf:XCTUnwrap(displaced)),original)}
            XCTAssertFalse(FileManager.default.fileExists(atPath:datedPending(f).path))
            XCTAssertTrue(try scopeNames(f).isEmpty)
            try originalUnchanged(f)
        }
    }

    func testDatedArchiveSameInodeChangedBytesAfterRenameRetainsUnownedFinal() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        var repository=f.repository
        repository.alterDatedArchiveAfterRenameForTesting=true
        var stage:URL?,original=Data(),oldStamp:stat?,captureError:Error?
        XCTAssertThrowsError(try repository.prepareDatedPriorArchive(f.receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{
                do {
                    if stage==nil,let copy=try self.stageAfterSourceCleanup(f) {
                        let partial=copy.appendingPathComponent("archive.zip.partial")
                        var info=stat()
                        guard lstat(partial.path,&info)==0 else {throw FixtureFailure.mismatch}
                        oldStamp=info;original=try Data(contentsOf:partial);stage=copy
                    }
                } catch {captureError=error}
                return f.receipt
            })) {
                // A real post-rename original-FD digest mismatch, not just
                // a test denial or a different inode, must refuse authority.
                XCTAssertEqual($0 as? DatedPortableZIP32.Failure,.changedCreator)
            }
        XCTAssertNil(captureError)
        let copy=try XCTUnwrap(stage),before=try XCTUnwrap(oldStamp)
        let final=copy.appendingPathComponent("archive.zip")
        XCTAssertFalse(FileManager.default.fileExists(atPath:copy.appendingPathComponent("archive.zip.partial").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:copy.appendingPathComponent("dated-origin.json").path))
        var after=stat()
        XCTAssertEqual(lstat(final.path,&after),0)
        XCTAssertEqual(after.st_dev,before.st_dev);XCTAssertEqual(after.st_ino,before.st_ino)
        XCTAssertEqual(after.st_size,before.st_size)
        XCTAssertEqual(after.st_mtimespec.tv_sec,before.st_mtimespec.tv_sec)
        XCTAssertEqual(after.st_mtimespec.tv_nsec,before.st_mtimespec.tv_nsec)
        XCTAssertTrue(after.st_ctimespec.tv_sec != before.st_ctimespec.tv_sec
            || after.st_ctimespec.tv_nsec != before.st_ctimespec.tv_nsec)
        let first=try XCTUnwrap(original.first)
        var changed=original;changed[changed.startIndex]=first ^ 0xff
        // Same inode, size and restored mtime do not permit cached SHA or
        // new cleanup authority. The uncertain final bytes are retained.
        XCTAssertEqual(try Data(contentsOf:final),changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath:datedPending(f).path))
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testDatedArchiveRefusesStructurallyInvalidButHashBoundSyntheticPriorReceipt() throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        // The actual publisher validates inner inventory/hash/preference
        // roles, but source structural proof must be freshly checked by
        // this dated backend. Only a disposable synthetic copy is damaged.
        let folder=f.root.appendingPathComponent("synthetic-damaged-source",isDirectory:true)
        try f.repository.materialize(f.selected.id,to:folder)
        let db=folder.appendingPathComponent("history.sqlite")
        var bytes=try Data(contentsOf:db)
        bytes[bytes.startIndex]^=0xff;try bytes.write(to:db)
        let manifestURL=folder.appendingPathComponent("manifest.json")
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:manifestURL)) as? [String:Any])
        var records=try XCTUnwrap(json["files"] as? [[String:Any]])
        let index=try XCTUnwrap(records.firstIndex(where:{($0["path"] as? String)=="history.sqlite"}))
        records[index]["sha256"]=PersistenceDiagnostics.digest(bytes);records[index]["bytes"]=bytes.count
        json["files"]=records
        let metadata=try JSONSerialization.data(withJSONObject:json,options:[.sortedKeys])
        try metadata.write(to:manifestURL)
        let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
        let manifest=try decoder.decode(PersistenceDiagnostics.Manifest.self,from:metadata)
        let published=try DailyLocalBackup.publishVerifiedSnapshot(folder:folder,manifest:manifest,
            repository:f.repository,now:Date())
        try DailyLocalBackup.recordVerified(published,defaults:f.defaults)
        let receipt=try XCTUnwrap(DailyLocalBackup.recordedReceipt(f.defaults))
        let selectedReceipt=try XCTUnwrap(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey))
        XCTAssertEqual(try f.repository.verifyAndIdentify(receipt.identity.id),receipt.identity)
        XCTAssertThrowsError(try f.repository.prepareDatedPriorArchive(receipt,support:f.support,
            cancellation:.init(),progress:nil,currentReceipt:{receipt}))
        try assertNoDatedOutput(f)
        XCTAssertEqual(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey),selectedReceipt)
        XCTAssertEqual(try f.repository.verifyAndIdentify(receipt.identity.id),receipt.identity)
        XCTAssertEqual(try f.repository.verifyAndIdentify(f.selected.id),f.receipt.identity)
        XCTAssertEqual(try f.database.samples(from:0,through:1000).map(\.unix),[100])
    }


    // MARK: - Dated local handoff and restart identity (B3)

    func testDatedRoutePresentationNeverLabelsCurrentBackupOrEnablesRestoreDuringDatedWork() {
        // This is the exact presentation helper used by both actual More
        // controls. Ordinary idle/current/recovery behavior is unchanged.
        typealias Route=DatedArchiveHandoff.RoutePresentation
        let idle=Route(busy:false,recoveryActive:false,datedTaskActive:false,datedTokenActive:false,
            datedFilesActive:false,datedConsentActive:false)
        XCTAssertFalse(idle.showsCurrentCreating);XCTAssertFalse(idle.restoreDisabled)
        let current=Route(busy:true,recoveryActive:false,datedTaskActive:false,datedTokenActive:false,
            datedFilesActive:false,datedConsentActive:false)
        XCTAssertTrue(current.showsCurrentCreating);XCTAssertFalse(current.restoreDisabled)
        let recovery=Route(busy:true,recoveryActive:true,datedTaskActive:false,datedTokenActive:false,
            datedFilesActive:false,datedConsentActive:false)
        XCTAssertFalse(recovery.showsCurrentCreating);XCTAssertTrue(recovery.restoreDisabled)
        // Consent (before busy), protected backend task/token, Files picker
        // and post-callback local recheck each block restore. Busy alone
        // cannot turn a dated-only preparation into "Creating backup…".
        for phase in 1...15 {
            for busy in [false,true] {
                let dated=Route(busy:busy,recoveryActive:false,
                    datedTaskActive:(phase & 1) != 0,datedTokenActive:(phase & 2) != 0,
                    datedFilesActive:(phase & 4) != 0,datedConsentActive:(phase & 8) != 0)
                XCTAssertFalse(dated.showsCurrentCreating,"Dated phase \(phase)")
                XCTAssertTrue(dated.restoreDisabled,"Dated phase \(phase)")
            }
        }
    }

    func testDatedPrivateArtifactReceiptIsNotBackupPreferenceOrFreshnessKey() throws {
        XCTAssertFalse(PersistenceDiagnostics.permittedKey(DatedArchiveHandoff.receiptKey))
        XCTAssertFalse(PersistenceDiagnostics.PreferenceSource.defaults().keys.contains(DatedArchiveHandoff.receiptKey))
        XCTAssertNotEqual(DatedArchiveHandoff.receiptKey,DailyLocalBackup.verifiedReceiptKey)
        XCTAssertNotEqual(DatedArchiveHandoff.receiptKey,ExternalBackupTransport.receiptKey)
    }

    func testDatedSavedArtifactReverifiesAfterActorRestartAndNewerAutomaticReceipt() async throws {
        let f=try fixture(encrypted:true);defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let actor=DailyLocalBackup()
        let prepared=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
            confirmedOlderPlaintextExport:true,supportDirectory:f.support,
            isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
        let saved=try XCTUnwrap(DatedArchiveHandoff.recorded(f.defaults))
        XCTAssertEqual(saved,prepared.pendingReceipt)
        XCTAssertEqual(DatedArchiveHandoff.pendingStatus(support:f.support,defaults:f.defaults),
            .recorded(operationID:prepared.operationID,date:prepared.capturedAt,bytes:Int64(prepared.archiveBytes)))
        let savedBytes=try XCTUnwrap(f.defaults.data(forKey:DatedArchiveHandoff.receiptKey))
        // Another genuine automatic snapshot advances the currently
        // recorded receipt. It must never relabel the immutable older ZIP.
        try f.database.commit([sample(200)])
        let later=try publish(support:f.support,documents:f.documents,defaults:f.defaults,repository:f.repository,
            destination:f.root,outerDate:Date())
        try DailyLocalBackup.recordVerified(later,defaults:f.defaults)
        let current=try XCTUnwrap(DailyLocalBackup.recordedReceipt(f.defaults))
        XCTAssertNotEqual(current,f.receipt)
        let currentBytes=try XCTUnwrap(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey))
        // A different actor instance with no previous in-memory lease.
        // All local pending expected identity comes from the durable receipt.
        let restarted=DailyLocalBackup()
        do {
            _=try await restarted.prepareDatedFilesHandoff(expectedOperationID:prepared.operationID,
                confirmedOlderPlaintextExport:false,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,cancellation:.init())
            XCTFail("Files plaintext consent is required independently of preparation")
        } catch {}
        let token=ChunkedBackupRepository.ReceiptProofCancellation();token.cancel()
        do {
            _=try await restarted.prepareDatedFilesHandoff(expectedOperationID:prepared.operationID,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,cancellation:token)
            XCTFail("Cancelled relaunch revalidation must not return Files URL")
        } catch {XCTAssertTrue(error is CancellationError)}
        let request=try await restarted.prepareDatedFilesHandoff(expectedOperationID:prepared.operationID,
            confirmedOlderPlaintextExport:true,supportDirectory:f.support,
            isolatedDefaultsSuite:f.suite,cancellation:.init())
        XCTAssertEqual(request.artifact,saved)
        XCTAssertEqual(request.transport.localZIP,prepared.archiveURL)
        XCTAssertEqual(request.transport.snapshotCreatedAt,f.receipt.capturedAt)
        XCTAssertEqual(request.transport.archive.sha256,prepared.sha256)
        XCTAssertEqual(request.transport.archive.bytes,Int64(prepared.archiveBytes))
        let cancelled=try await restarted.finishDatedFilesHandoff(request,outcome:.cancelled,
            supportDirectory:f.support,isolatedDefaultsSuite:f.suite,cancellation:.init())
        XCTAssertFalse(cancelled)
        let handedOff=try await restarted.finishDatedFilesHandoff(request,outcome:.handedOff,
            supportDirectory:f.support,isolatedDefaultsSuite:f.suite,cancellation:.init())
        XCTAssertTrue(handedOff) // local source recheck only, no destination proof
        XCTAssertNil(ExternalBackupTransport.lastReceipt(defaults:f.defaults))
        XCTAssertEqual(f.defaults.data(forKey:DatedArchiveHandoff.receiptKey),savedBytes)
        XCTAssertEqual(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey),currentBytes)
        let preview=try StrapBackup.inspect(request.transport.localZIP)
        defer {StrapBackup.discard(preview)}
        XCTAssertEqual(preview.manifest.createdAt,f.receipt.innerCreatedAt)
        let old=try HistoryDatabase(url:preview.folder.appendingPathComponent("history.sqlite"),readOnly:true)
        XCTAssertEqual(try old.samples(from:0,through:1000).map(\.unix),[100])
        XCTAssertEqual(try f.database.samples(from:0,through:1000).map(\.unix),[100,200])
        XCTAssertTrue(FileManager.default.fileExists(atPath:prepared.archiveURL.path))
    }

    func testDatedPendingMarkerAloneNeverAdoptedAfterMissingDurableReceipt() async throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let actor=DailyLocalBackup()
        let saved=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
            confirmedOlderPlaintextExport:true,supportDirectory:f.support,
            isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
        let markerURL=datedPending(f).appendingPathComponent("dated-origin.json")
        let marker=try Data(contentsOf:markerURL),zip=try Data(contentsOf:saved.archiveURL)
        // Simulated interruption/loss of the separate trusted local receipt.
        // The marker and ZIP alone cannot be adopted or overwritten.
        f.defaults.removeObject(forKey:DatedArchiveHandoff.receiptKey)
        XCTAssertEqual(DatedArchiveHandoff.pendingStatus(support:f.support,defaults:f.defaults),.held)
        let restarted=DailyLocalBackup()
        do {
            _=try await restarted.prepareDatedFilesHandoff(expectedOperationID:saved.operationID,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,cancellation:.init())
            XCTFail("No durable expected identity, no Files handoff")
        } catch {}
        do {
            _=try await restarted.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
            XCTFail("Existing unknown dated pending must not be overwritten")
        } catch {}
        XCTAssertEqual(try Data(contentsOf:markerURL),marker)
        XCTAssertEqual(try Data(contentsOf:saved.archiveURL),zip)
        XCTAssertNil(f.defaults.data(forKey:DatedArchiveHandoff.receiptKey))
        try originalUnchanged(f)
    }

    func testDatedPendingMalformedDurableReceiptWithoutFolderBlocksNewPreparation() async throws {
        let f=try fixture();defer {dispose(f)}
        let malformed=Data("unknown durable identity".utf8)
        f.defaults.set(malformed,forKey:DatedArchiveHandoff.receiptKey)
        XCTAssertEqual(DatedArchiveHandoff.pendingStatus(support:f.support,defaults:f.defaults),.held)
        let actor=DailyLocalBackup()
        do {
            _=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
            XCTFail("Malformed prior identity must not be replaced")
        } catch {}
        try assertNoDatedOutput(f)
        XCTAssertEqual(f.defaults.data(forKey:DatedArchiveHandoff.receiptKey),malformed)
        try originalUnchanged(f)
    }

    func testDatedPendingRelaunchRejectsSameBytesReplacementAndUnrecognizedDirectoryEntries() async throws {
        for mode in 0..<5 {
            let f=try fixture();defer {dispose(f)}
            try requireActualProtectionCapability(f)
            let actor=DailyLocalBackup()
            let saved=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
            let marker=datedPending(f).appendingPathComponent("dated-origin.json")
            let encoded=try Data(contentsOf:saved.archiveURL),origin=try Data(contentsOf:marker)
            let receipt=try XCTUnwrap(f.defaults.data(forKey:DatedArchiveHandoff.receiptKey))
            let displaced=f.root.appendingPathComponent("displaced-synthetic")
            let extra=datedPending(f).appendingPathComponent("unknown-entry")
            if mode==0 {
                try FileManager.default.moveItem(at:saved.archiveURL,to:displaced)
                try encoded.write(to:saved.archiveURL)
            } else if mode==1 {
                try FileManager.default.moveItem(at:marker,to:displaced)
                try origin.write(to:marker)
            } else if mode==2 {
                try FileManager.default.moveItem(at:datedPending(f),to:displaced)
                try FileManager.default.createDirectory(at:datedPending(f),withIntermediateDirectories:false)
                try encoded.write(to:saved.archiveURL);try origin.write(to:marker)
            } else if mode==3 {
                try Data("unrecognized extra".utf8).write(to:extra)
            } else {
                XCTAssertEqual(chmod(saved.archiveURL.path,mode_t(0o644)),0)
            }
            let restarted=DailyLocalBackup()
            do {
                _=try await restarted.prepareDatedFilesHandoff(expectedOperationID:saved.operationID,
                    confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                    isolatedDefaultsSuite:f.suite,cancellation:.init())
                XCTFail("Replacement or unknown inventory must not become a Files source")
            } catch {}
            XCTAssertEqual(try Data(contentsOf:saved.archiveURL),encoded)
            XCTAssertEqual(try Data(contentsOf:marker),origin)
            if mode==0 {XCTAssertEqual(try Data(contentsOf:displaced),encoded)}
            if mode==1 {XCTAssertEqual(try Data(contentsOf:displaced),origin)}
            if mode==2 {
                XCTAssertEqual(try Data(contentsOf:displaced.appendingPathComponent("archive.zip")),encoded)
            }
            if mode==3 {XCTAssertEqual(try Data(contentsOf:extra),Data("unrecognized extra".utf8))}
            if mode==4 {
                var permissions=stat()
                XCTAssertEqual(lstat(saved.archiveURL.path,&permissions),0)
                XCTAssertNotEqual(permissions.st_mode & mode_t(0o077),0)
            }
            XCTAssertEqual(f.defaults.data(forKey:DatedArchiveHandoff.receiptKey),receipt)
            try originalUnchanged(f)
        }
    }

    func testDatedFilesCallbackRechecksExactLocalBytesAndNeverRecordsLegacyHandoff() async throws {
        let f=try fixture();defer {dispose(f)}
        try requireActualProtectionCapability(f)
        let actor=DailyLocalBackup()
        let saved=try await actor.prepareRecordedPriorDatedArchive(expectedReceipt:f.receipt,
            confirmedOlderPlaintextExport:true,supportDirectory:f.support,
            isolatedDefaultsSuite:f.suite,keyStore:f.keyStore,cancellation:.init())
        let request=try await actor.prepareDatedFilesHandoff(expectedOperationID:saved.operationID,
            confirmedOlderPlaintextExport:true,supportDirectory:f.support,
            isolatedDefaultsSuite:f.suite,cancellation:.init())
        var changed=try Data(contentsOf:saved.archiveURL)
        changed[changed.startIndex]^=1
        try changed.write(to:saved.archiveURL) // disposable synthetic adversary
        do {
            _=try await actor.finishDatedFilesHandoff(request,outcome:.handedOff,
                supportDirectory:f.support,isolatedDefaultsSuite:f.suite,cancellation:.init())
            XCTFail("System callback cannot bless a changed local archive")
        } catch {}
        XCTAssertNil(ExternalBackupTransport.lastReceipt(defaults:f.defaults))
        XCTAssertEqual(try Data(contentsOf:saved.archiveURL),changed)
        XCTAssertEqual(DatedArchiveHandoff.recorded(f.defaults),saved.pendingReceipt)
        try originalUnchanged(f)
    }


    #if DEBUG && targetEnvironment(simulator)
    // Parallel logic coverage only. The physical tests above keep their
    // actual native Complete/exclusion probe and all original assertions.
    // No synthetic result is passed to DailyLocalBackup's real dated route.
    private typealias SyntheticScope=ChunkedBackupRepository.SyntheticDatedFixtureScope
    private func syntheticFixture(encrypted:Bool=false,emptyRecoveryFiles:Int=0,
                                  recoveryPayload:Data?=nil)throws->(Fixture,SyntheticScope) {
        let scope=try SyntheticScope()
        do {
            let f=try buildFixture(root:scope.rootURL,support:scope.supportURL,documents:scope.documentsURL,
                encrypted:encrypted,emptyRecoveryFiles:emptyRecoveryFiles,recoveryPayload:recoveryPayload)
            return (f,scope)
        } catch {
            try? scope.dispose()
            throw error
        }
    }
    private func disposeSynthetic(_ f:Fixture,_ scope:SyntheticScope) {
        f.defaults.removePersistentDomain(forName:f.suite)
        guard f.databaseOwner.releaseBeforeUnlink() else {
            XCTFail("Retained fixture SQLite owner; disposable files were not unlinked")
            return
        }
        do {try scope.dispose()} catch {XCTFail("Generated fixture root identity changed; retained")}
    }

    /// The real producer and same dated engine consume multiple read pieces;
    /// synthetic protection models remain distinct from physical metadata.
    func testSimulatorModelPooledMultiPieceSourceAndArchivedBytesRemainExact()throws {
        let size=ChunkedBackupRepository.chunkSize
        var payload=Data("\"".utf8)
        payload.append(Data(repeating:0x61,count:3*size+17))
        payload.append(0x22)
        let logicalPath="sleep-recovery/multi-piece.json"
        let (f,scope)=try syntheticFixture(recoveryPayload:payload)
        defer {disposeSynthetic(f,scope)}
        let entry=try XCTUnwrap(f.selected.files.first(where:{$0.path==logicalPath}))
        XCTAssertEqual(entry.bytes,Int64(payload.count))
        XCTAssertEqual(entry.chunks.count,4)
        XCTAssertEqual(entry.sha256,SHA256.hash(data:payload).map{String(format:"%02x",$0)}.joined())
        let result=try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt})
        let archive=try PersistenceDiagnostics.fileRecord(result.archiveURL,relativePath:"archive.zip")
        XCTAssertEqual(UInt64(archive.bytes),result.archiveBytes)
        XCTAssertEqual(archive.sha256,result.sha256)
        let preview=try StrapBackup.inspect(result.archiveURL)
        defer {StrapBackup.discard(preview)}
        XCTAssertTrue(preview.isDisposable)
        let recovered=preview.folder.appendingPathComponent(logicalPath)
        XCTAssertEqual(try Data(contentsOf:recovered),payload)
        XCTAssertEqual(try PersistenceDiagnostics.fileRecord(recovered,relativePath:logicalPath).sha256,entry.sha256)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        XCTAssertEqual(try Data(contentsOf:f.support.appendingPathComponent(logicalPath)),payload)
        try originalUnchanged(f)
    }

    func testSimulatorModelRealV1V2ProducerFullDatedArchiveOnlyContainsOldRows()throws {
        for encrypted in [false,true] {
            let (f,scope)=try syntheticFixture(encrypted:encrypted);defer {disposeSynthetic(f,scope)}
            let originalKey=f.keyStore.key
            try f.database.commit([sample(200)])
            let legacy=f.support.appendingPathComponent("portable-backup-pending",isDirectory:true)
            try FileManager.default.createDirectory(at:legacy,withIntermediateDirectories:false)
            let legacyMarker=legacy.appendingPathComponent("unrelated-legacy-job")
            let sentinel=Data("existing separate pending".utf8);try sentinel.write(to:legacyMarker)
            let result=try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt})
            XCTAssertEqual(result.capturedAt,f.receipt.capturedAt)
            XCTAssertEqual(result.sourceVerifiedAt,f.receipt.verifiedAt)
            XCTAssertEqual(result.archiveURL,datedPending(f).appendingPathComponent("archive.zip"))
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:datedPending(f).path)),
                ["archive.zip","dated-origin.json"])
            XCTAssertFalse(FileManager.default.fileExists(atPath:datedReservation(f).path))
            XCTAssertTrue(try scopeNames(f).isEmpty)
            // The modeled metadata did not promise hardware encryption or
            // OS backup exclusion. All actual descriptor modes/hash checks,
            // bytes, receipt binding, and existing importer remain real.
            for (url,mode) in [(datedPending(f),0o700),(result.archiveURL,0o600),
                (datedPending(f).appendingPathComponent("dated-origin.json"),0o600)] {
                var info=stat()
                XCTAssertEqual(lstat(url.path,&info),0)
                XCTAssertEqual(Int(info.st_mode & mode_t(0o777)),mode)
            }
            let archiveRecord=try PersistenceDiagnostics.fileRecord(result.archiveURL,relativePath:"archive.zip")
            XCTAssertEqual(UInt64(archiveRecord.bytes),result.archiveBytes)
            XCTAssertEqual(archiveRecord.sha256,result.sha256)
            let markerURL=datedPending(f).appendingPathComponent("dated-origin.json")
            let marker=try Data(contentsOf:markerURL)
            let object=try XCTUnwrap(JSONSerialization.jsonObject(with:marker) as? [String:Any])
            XCTAssertEqual(object["version"] as? Int,1)
            XCTAssertEqual(object["archiveSHA256"] as? String,result.sha256)
            XCTAssertEqual((object["archiveBytes"] as? NSNumber)?.uint64Value,result.archiveBytes)
            let preview=try StrapBackup.inspect(result.archiveURL)
            defer {StrapBackup.discard(preview)}
            XCTAssertTrue(preview.isDisposable)
            XCTAssertEqual(preview.manifest.createdAt,f.receipt.innerCreatedAt)
            XCTAssertEqual(preview.manifest.database?.rows,1)
            XCTAssertEqual(preview.manifest.database?.oldestUnix,100)
            XCTAssertEqual(preview.manifest.database?.latestUnix,100)
            XCTAssertTrue(preview.manifest.files.contains(where:{
                $0.path=="source-inventory/strap-history-v18.sqlite"
                    && $0.sha256==PersistenceDiagnostics.unreadLiveFileDigest
            }))
            XCTAssertFalse(FileManager.default.fileExists(atPath:preview.folder.appendingPathComponent("source-inventory").path))
            for entry in f.selected.files {
                let actual=try PersistenceDiagnostics.fileRecord(preview.folder.appendingPathComponent(entry.path),relativePath:entry.path)
                XCTAssertEqual(Int64(actual.bytes),entry.bytes);XCTAssertEqual(actual.sha256,entry.sha256)
            }
            // Use the existing checked close/standalone private reader, not
            // a reader retained across disposal of the synthetic preview.
            try HistoryDatabase.withVerifiedStandaloneRestoreSource(preview.folder.appendingPathComponent("history.sqlite")) { old in
                XCTAssertEqual(try old.samples(from:0,through:1000).map(\.unix),[100])
            }
            // A modeled authority is one-shot, and its output cannot be
            // adopted or offered to the real Files/current-backup route.
            XCTAssertThrowsError(try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt})) {
                    XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.invalidContext)
                }
            XCTAssertEqual(try Data(contentsOf:markerURL),marker)
            XCTAssertEqual(try PersistenceDiagnostics.fileRecord(result.archiveURL,relativePath:"archive.zip").sha256,result.sha256)
            XCTAssertEqual(try Data(contentsOf:legacyMarker),sentinel)
            XCTAssertEqual(f.keyStore.key,originalKey)
            try originalUnchanged(f,liveUnix:[100,200])
        }
    }

    func testSimulatorModelActualAncestorAndRevokedRetainedLease()throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        var repository=f.repository
        repository.denyReceiptScratchAscentAboveParentForTesting=true
        var escaped:ChunkedBackupRepository.DatedReceiptCopyLease?
        let result=try repository.testWithSyntheticDatedReceiptCopy(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt}) { lease in
                escaped=lease
                let privateScope=try self.stage(f)
                for url in [privateScope.reservation,privateScope.copy] {
                    var info=stat();XCTAssertEqual(lstat(url.path,&info),0)
                    XCTAssertEqual(info.st_mode & mode_t(0o777),mode_t(0o700))
                }
                for entry in try lease.fileEntries() {
                    var info=stat()
                    XCTAssertEqual(lstat(privateScope.copy.appendingPathComponent(entry.path).path,&info),0)
                    XCTAssertEqual(info.st_mode & mode_t(0o777),mode_t(0o600))
                }
                var count=0
                try lease.forEachVerifiedChunk("history.sqlite"){count+=$0.count}
                XCTAssertGreaterThanOrEqual(count,512)
                return true
            }
        XCTAssertTrue(result.observed)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        let revoked=try XCTUnwrap(escaped)
        XCTAssertThrowsError(try revoked.fileEntries())
        XCTAssertThrowsError(try revoked.forEachVerifiedChunk("history.sqlite"){_ in XCTFail("Revoked scope read")})
        try originalUnchanged(f)
    }

    func testSimulatorModelScopeCannotAdoptForeignRepositoryOrChangeNativePolicy()throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        let wrong=ChunkedBackupRepository(root:f.support.appendingPathComponent("unknown-repository"))
        XCTAssertThrowsError(try wrong.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt})) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.invalidContext)
            }
        XCTAssertFalse(FileManager.default.fileExists(atPath:wrong.root.path))
        let repository=f.repository.root
        let aliasTarget=repository.deletingLastPathComponent().appendingPathComponent("displaced-owned-repository")
        try FileManager.default.moveItem(at:repository,to:aliasTarget)
        do {
            // Even a symlink back to the exact original directory is not
            // the exclusive root binding created for this synthetic fixture.
            try FileManager.default.createSymbolicLink(at:repository,withDestinationURL:aliasTarget)
            defer {try? FileManager.default.removeItem(at:repository)}
            XCTAssertThrowsError(try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}))
        } catch {
            try? FileManager.default.moveItem(at:aliasTarget,to:repository)
            throw error
        }
        try FileManager.default.moveItem(at:aliasTarget,to:repository)
        try assertNoDatedOutput(f)
        // Merely creating the synthetic capability must never set a flag
        // on the normal source/packaging route. On this simulator if native
        // metadata is unavailable, the actual normal route must still refuse.
        if try !actualProtectionCapability(f) {
            XCTAssertThrowsError(try f.repository.prepareDatedPriorArchive(f.receipt,support:f.support,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt})) {
                    XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.protectionUnavailable)
                }
            try assertNoDatedOutput(f)
        }
        try originalUnchanged(f)
    }

    func testSimulatorModelConsumerReplacementSameBytesCannotReblessNewInode() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        var replaced:URL?,displaced:URL?,original=Data()
        do {
            _=try f.repository.testWithSyntheticDatedReceiptCopy(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){ lease in
                // The caller has no production path accessor. Only this test
                // knows its own unique synthetic scope and injects replacement.
                _=try lease.fileEntries()
                let owned=try self.stage(f).copy.appendingPathComponent("history.sqlite")
                let moved=owned.deletingLastPathComponent().appendingPathComponent("displaced-synthetic.sqlite")
                original=try Data(contentsOf:owned)
                try FileManager.default.moveItem(at:owned,to:moved)
                try original.write(to:owned)
                replaced=owned;displaced=moved
                return true
            }
            XCTFail("Same bytes at a different inode cannot qualify")
        } catch {}
        // The descriptor ownership cleanup must never remove either unknown
        // replacement name or an original node at an unproved new name.
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(replaced)),original)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(displaced)),original)
        try originalUnchanged(f)
    }

    func testSimulatorModelSameInodeMutateRestoreBeforeFirstObservationCannotReblessOrCleanup() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        var calls=0,entered=false,injectedError:Error?,altered:URL?,original=Data()
        XCTAssertThrowsError(try f.repository.testWithSyntheticDatedReceiptCopy(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{
                calls+=1
                if calls==2 {
                    do {
                        // Receipt callback occurs after the original writer
                        // closed, but BEFORE its first all-file observation.
                        let file=try self.stage(f).copy.appendingPathComponent("history.sqlite")
                        original=try Data(contentsOf:file)
                        let first=try XCTUnwrap(original.first)
                        var old=stat(),changed=stat()
                        guard lstat(file.path,&old)==0 else {throw FixtureFailure.mismatch}
                        let fd=try FileHandle(forWritingTo:file)
                        defer {try? fd.close()}
                        try fd.write(contentsOf:Data([first ^ 0xff]))
                        try fd.seek(toOffset:0)
                        try fd.write(contentsOf:Data([first]))
                        try fd.synchronize();try fd.close()
                        // Restore the exact original timestamps as well as
                        // bytes; ctime must still reveal the foreign write.
                        let times=[old.st_atimespec,old.st_mtimespec]
                        guard times.withUnsafeBufferPointer({ ts in
                            file.path.withCString{utimensat(AT_FDCWD,$0,ts.baseAddress,0)}
                        })==0,lstat(file.path,&changed)==0 else {throw FixtureFailure.mismatch}
                        XCTAssertEqual(changed.st_dev,old.st_dev)
                        XCTAssertEqual(changed.st_ino,old.st_ino)
                        XCTAssertEqual(changed.st_size,old.st_size)
                        XCTAssertEqual(changed.st_mtimespec.tv_sec,old.st_mtimespec.tv_sec)
                        XCTAssertEqual(changed.st_mtimespec.tv_nsec,old.st_mtimespec.tv_nsec)
                        XCTAssertTrue(changed.st_ctimespec.tv_sec != old.st_ctimespec.tv_sec
                            || changed.st_ctimespec.tv_nsec != old.st_ctimespec.tv_nsec)
                        XCTAssertEqual(try Data(contentsOf:file),original)
                        altered=file
                    } catch {injectedError=error}
                }
                return f.receipt
            },consume:{_ in entered=true;return true})) {
                XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.scopeUnavailable)
            }
        XCTAssertNil(injectedError)
        XCTAssertEqual(calls,2)
        XCTAssertFalse(entered)
        // Unknown altered stamp is retained even though the original inode,
        // size, mtime and bytes have all been restored.
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(altered)),original)
        try originalUnchanged(f)
    }

    func testSimulatorModelReentrantReadCannotBeCaughtIntoSuccessfulLease() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        var entered=false
        do {
            _=try f.repository.testWithSyntheticDatedReceiptCopy(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt}){ lease in
                    entered=true
                    do {
                        try lease.forEachVerifiedChunk("history.sqlite"){_ in
                            XCTAssertThrowsError(try lease.forEachVerifiedChunk("manifest.json"){_ in
                                XCTFail("No reentrant read")
                            })
                        }
                    } catch {}
                    return true
                }
            XCTFail("A rejected reentrant read must leave the scope held")
        } catch {}
        XCTAssertTrue(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testSimulatorModelCancellationDuringConsumerCannotBeCaughtIntoSuccess() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        var entered=false
        do {
            _=try f.repository.testWithSyntheticDatedReceiptCopy(f.receipt,scope:scope,
                cancellation:token,progress:nil,currentReceipt:{f.receipt}){ lease in
                entered=true
                do {try lease.forEachVerifiedChunk("history.sqlite"){_ in token.cancel()}}
                catch {}
                // A callback ignoring its canceled read cannot return a
                // successfully completed scope.
                return true
            }
            XCTFail("Consumer cancellation cannot be swallowed")
        } catch {}
        XCTAssertTrue(entered)
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testSimulatorModelDatedArchiveOutputOnlyProtectionDenialsRetainOriginalAndNoPlaintext() throws {
        for denyFile in [false,true] {
            let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
            var repository=f.repository
            repository.denyDatedArchiveProtectionForTesting = !denyFile
            repository.denyDatedArchiveFileProtectionForTesting = denyFile
            XCTAssertThrowsError(try repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{f.receipt})) {
                    XCTAssertEqual($0 as? ChunkedBackupRepository.DatedCopyFailure,.protectionUnavailable)
                }
            try assertNoDatedOutput(f)
            try originalUnchanged(f)
        }
    }

    func testSimulatorModelDatedArchiveLowSpaceAndBothCancelLatchesCleanProvenPartialOnly() throws {
        for mode in 0..<3 {
            let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
            var repository=f.repository,triggered=false
            let token=ChunkedBackupRepository.ReceiptProofCancellation()
            let progress=Progress(totalUnitCount:0)
            repository.availableBytes={_ in
                if let stage=try? self.datedArchiveStage(f),
                   let attrs=try? FileManager.default.attributesOfItem(atPath:stage.appendingPathComponent("archive.zip.partial").path),
                   let bytes=(attrs[.size] as? NSNumber)?.int64Value,bytes>0 {
                    triggered=true
                    if mode==0{return 0}
                    if mode==1{token.cancel()}else{progress.cancel()}
                }
                return Int64.max
            }
            XCTAssertThrowsError(try repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:token,progress:progress,currentReceipt:{f.receipt})) {
                    if mode==0 {XCTAssertEqual($0 as? DatedPortableZIP32.Failure,.insufficientSpace)}
                    else {XCTAssertTrue($0 is CancellationError)}
                }
            XCTAssertTrue(triggered)
            // Ordinary cancel/low capacity after real successful writes
            // retains exact transition stamps and cleans just this partial.
            try assertNoDatedOutput(f)
            try originalUnchanged(f)
        }
    }

    func testSimulatorModelDatedArchiveOuterSharedLockActuallyRemainsHeldAfterSourceCleanup() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        var checked=false,probeError:Error?
        let result=try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{
                do {
                    if !checked,try self.stageAfterSourceCleanup(f) != nil {
                        let lock=f.repository.root.appendingPathComponent(".lock")
                        let fd=open(lock.path,O_RDWR|O_NOFOLLOW)
                        guard fd>=0 else {throw FixtureFailure.mismatch}
                        defer {close(fd)}
                        let probe=flock(fd,LOCK_EX|LOCK_NB)
                        let code=errno
                        if probe==0 {_ = flock(fd,LOCK_UN)}
                        XCTAssertEqual(probe,-1,"Separate exclusive writer must not enter between source cleanup and output proof")
                        XCTAssertTrue(code==EWOULDBLOCK || code==EAGAIN)
                        checked=true
                    }
                } catch {probeError=error}
                return f.receipt
            })
        XCTAssertTrue(checked);XCTAssertNil(probeError)
        XCTAssertTrue(FileManager.default.fileExists(atPath:result.archiveURL.path))
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testSimulatorModelDatedArchiveReceiptSourceChangeOrCancelAfterSourceCleanupFailsClosed() throws {
        for mode in 0..<3 {
            let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
            let token=ChunkedBackupRepository.ReceiptProofCancellation()
            let source=f.repository.root.appendingPathComponent("snapshots/"+f.selected.id+".json")
            var mutated=f.originalManifest;mutated[mutated.startIndex]^=1
            let other=DailyLocalBackup.VerifiedReceipt(version:1,identity:f.receipt.identity,
                innerCreatedAt:f.receipt.innerCreatedAt.addingTimeInterval(-1),verifiedAt:f.receipt.verifiedAt)
            var triggered=false,injectedError:Error?
            defer {try? f.originalManifest.write(to:source)}
            XCTAssertThrowsError(try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:token,progress:nil,currentReceipt:{
                    do {
                        if !triggered,try self.stageAfterSourceCleanup(f) != nil {
                            triggered=true
                            if mode==0{return other}
                            if mode==1{try mutated.write(to:source)}
                            if mode==2{token.cancel()}
                        }
                    } catch {injectedError=error}
                    return f.receipt
                }))
            XCTAssertTrue(triggered);XCTAssertNil(injectedError)
            try assertNoDatedOutput(f)
            if mode==1 {
                XCTAssertEqual(try Data(contentsOf:source),mutated)
                try f.originalManifest.write(to:source)
            }
            try originalUnchanged(f)
        }
    }

    func testSimulatorModelDatedArchiveOriginalOutputReplacementOrOccupiedFinalAfterSourceCleanupIsNeverBlessedOrRemoved() throws {
        for replace in [false,true] {
            let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
            let sentinel=Data("foreign dated artifact".utf8)
            var foreign:URL?,displaced:URL?,original=Data(),injectedError:Error?
            XCTAssertThrowsError(try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
                cancellation:.init(),progress:nil,currentReceipt:{
                    do {
                        if foreign==nil,let stage=try self.stageAfterSourceCleanup(f) {
                            let partial=stage.appendingPathComponent("archive.zip.partial")
                            if replace {
                                let old=stage.appendingPathComponent("displaced-owned-synthetic")
                                original=try Data(contentsOf:partial)
                                try FileManager.default.moveItem(at:partial,to:old)
                                try sentinel.write(to:partial)
                                displaced=old;foreign=partial
                            } else {
                                let occupied=stage.appendingPathComponent("archive.zip")
                                try sentinel.write(to:occupied);foreign=occupied
                            }
                        }
                    } catch {injectedError=error}
                    return f.receipt
                }))
            XCTAssertNil(injectedError)
            XCTAssertEqual(try Data(contentsOf:XCTUnwrap(foreign)),sentinel)
            if replace {XCTAssertEqual(try Data(contentsOf:XCTUnwrap(displaced)),original)}
            XCTAssertFalse(FileManager.default.fileExists(atPath:datedPending(f).path))
            XCTAssertTrue(try scopeNames(f).isEmpty)
            try originalUnchanged(f)
        }
    }

    func testSimulatorModelDatedArchiveSameInodeChangedBytesAfterRenameRetainsUnownedFinal() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        var repository=f.repository
        repository.alterDatedArchiveAfterRenameForTesting=true
        var stage:URL?,original=Data(),oldStamp:stat?,captureError:Error?
        XCTAssertThrowsError(try repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{
                do {
                    if stage==nil,let copy=try self.stageAfterSourceCleanup(f) {
                        let partial=copy.appendingPathComponent("archive.zip.partial")
                        var info=stat()
                        guard lstat(partial.path,&info)==0 else {throw FixtureFailure.mismatch}
                        oldStamp=info;original=try Data(contentsOf:partial);stage=copy
                    }
                } catch {captureError=error}
                return f.receipt
            })) {
                // A real post-rename original-FD digest mismatch, not just
                // a test denial or a different inode, must refuse authority.
                XCTAssertEqual($0 as? DatedPortableZIP32.Failure,.changedCreator)
            }
        XCTAssertNil(captureError)
        let copy=try XCTUnwrap(stage),before=try XCTUnwrap(oldStamp)
        let final=copy.appendingPathComponent("archive.zip")
        XCTAssertFalse(FileManager.default.fileExists(atPath:copy.appendingPathComponent("archive.zip.partial").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:copy.appendingPathComponent("dated-origin.json").path))
        var after=stat()
        XCTAssertEqual(lstat(final.path,&after),0)
        XCTAssertEqual(after.st_dev,before.st_dev);XCTAssertEqual(after.st_ino,before.st_ino)
        XCTAssertEqual(after.st_size,before.st_size)
        XCTAssertEqual(after.st_mtimespec.tv_sec,before.st_mtimespec.tv_sec)
        XCTAssertEqual(after.st_mtimespec.tv_nsec,before.st_mtimespec.tv_nsec)
        XCTAssertTrue(after.st_ctimespec.tv_sec != before.st_ctimespec.tv_sec
            || after.st_ctimespec.tv_nsec != before.st_ctimespec.tv_nsec)
        let first=try XCTUnwrap(original.first)
        var changed=original;changed[changed.startIndex]=first ^ 0xff
        // Same inode, size and restored mtime do not permit cached SHA or
        // new cleanup authority. The uncertain final bytes are retained.
        XCTAssertEqual(try Data(contentsOf:final),changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath:datedPending(f).path))
        XCTAssertTrue(try scopeNames(f).isEmpty)
        try originalUnchanged(f)
    }

    func testSimulatorModelDatedArchiveRefusesStructurallyInvalidButHashBoundSyntheticPriorReceipt() throws {
        let (f,scope)=try syntheticFixture();defer {disposeSynthetic(f,scope)}
        // The actual publisher validates inner inventory/hash/preference
        // roles, but source structural proof must be freshly checked by
        // this dated backend. Only a disposable synthetic copy is damaged.
        let folder=f.root.appendingPathComponent("synthetic-damaged-source",isDirectory:true)
        try f.repository.materialize(f.selected.id,to:folder)
        let db=folder.appendingPathComponent("history.sqlite")
        var bytes=try Data(contentsOf:db)
        bytes[bytes.startIndex]^=0xff;try bytes.write(to:db)
        let manifestURL=folder.appendingPathComponent("manifest.json")
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:manifestURL)) as? [String:Any])
        var records=try XCTUnwrap(json["files"] as? [[String:Any]])
        let index=try XCTUnwrap(records.firstIndex(where:{($0["path"] as? String)=="history.sqlite"}))
        records[index]["sha256"]=PersistenceDiagnostics.digest(bytes);records[index]["bytes"]=bytes.count
        json["files"]=records
        let metadata=try JSONSerialization.data(withJSONObject:json,options:[.sortedKeys])
        try metadata.write(to:manifestURL)
        let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
        let manifest=try decoder.decode(PersistenceDiagnostics.Manifest.self,from:metadata)
        let published=try DailyLocalBackup.publishVerifiedSnapshot(folder:folder,manifest:manifest,
            repository:f.repository,now:Date())
        try DailyLocalBackup.recordVerified(published,defaults:f.defaults)
        let receipt=try XCTUnwrap(DailyLocalBackup.recordedReceipt(f.defaults))
        let selectedReceipt=try XCTUnwrap(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey))
        XCTAssertEqual(try f.repository.verifyAndIdentify(receipt.identity.id),receipt.identity)
        XCTAssertThrowsError(try f.repository.testPrepareSyntheticDatedArchive(receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{receipt}))
        try assertNoDatedOutput(f)
        XCTAssertEqual(f.defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey),selectedReceipt)
        XCTAssertEqual(try f.repository.verifyAndIdentify(receipt.identity.id),receipt.identity)
        XCTAssertEqual(try f.repository.verifyAndIdentify(f.selected.id),f.receipt.identity)
        XCTAssertEqual(try f.database.samples(from:0,through:1000).map(\.unix),[100])
    }


    // Contextual B3 integration must not promote model-only output into a
    // durable native receipt, even when its bytes/marker are valid. Keep
    // this on the main actor: the scope owns one synchronous fixture thread.
    @MainActor
    func testSimulatorModelOutputRemainsHeldAndCannotEnterNativeFilesHandoff() async throws {
        let (f,scope)=try syntheticFixture(encrypted:true)
        defer {disposeSynthetic(f,scope)}
        XCTAssertNil(f.defaults.object(forKey:DatedArchiveHandoff.receiptKey))
        XCTAssertEqual(DatedArchiveHandoff.pendingStatus(support:f.support,defaults:f.defaults),.none)
        let modeled=try f.repository.testPrepareSyntheticDatedArchive(f.receipt,scope:scope,
            cancellation:.init(),progress:nil,currentReceipt:{f.receipt})
        let markerURL=datedPending(f).appendingPathComponent("dated-origin.json")
        let marker=try Data(contentsOf:markerURL)
        let archive=try Data(contentsOf:modeled.archiveURL)
        XCTAssertFalse(archive.isEmpty)
        let origin=try JSONDecoder().decode(DatedArchiveHandoff.Origin.self,from:marker)
        XCTAssertEqual(origin.archiveSHA256,modeled.sha256)
        XCTAssertEqual(origin.sourceReceipt,f.receipt)
        XCTAssertEqual(UInt64(archive.count),modeled.archiveBytes)
        XCTAssertNil(DatedArchiveHandoff.recorded(f.defaults))
        XCTAssertNil(f.defaults.object(forKey:DatedArchiveHandoff.receiptKey))
        XCTAssertEqual(DatedArchiveHandoff.pendingStatus(support:f.support,defaults:f.defaults),.held)
        let actor=DailyLocalBackup()
        do {
            _=try await actor.prepareDatedFilesHandoff(expectedOperationID:origin.operationID,
                confirmedOlderPlaintextExport:true,supportDirectory:f.support,
                isolatedDefaultsSuite:f.suite,cancellation:.init())
            XCTFail("Modeled metadata cannot produce a native Files request")
        } catch {
            XCTAssertEqual(error as? DatedArchiveHandoff.Failure,DatedArchiveHandoff.Failure.held)
        }
        XCTAssertNil(DatedArchiveHandoff.recorded(f.defaults))
        XCTAssertNil(f.defaults.object(forKey:DatedArchiveHandoff.receiptKey))
        XCTAssertNil(ExternalBackupTransport.lastReceipt(defaults:f.defaults))
        XCTAssertEqual(DatedArchiveHandoff.pendingStatus(support:f.support,defaults:f.defaults),.held)
        XCTAssertEqual(try Data(contentsOf:markerURL),marker)
        XCTAssertEqual(try Data(contentsOf:modeled.archiveURL),archive)
        try originalUnchanged(f)
    }

    #endif
}

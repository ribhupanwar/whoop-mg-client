import XCTest
import CryptoKit
import Darwin
@testable import Strap

/// These are actual bounded FD byte-reader tests on disposable synthetic
/// files. No synthetic call can stand in for a user Files security grant.
final class DatedExternalReadbackTests:XCTestCase {
    private typealias R=DatedExternalReadback
    private struct Fixture {
        let root:URL,original:URL,copy:URL
        let bytes:Data,identity:ExternalBackupTransport.Identity,node:DatedArchiveHandoff.Node
    }
    private func digest(_ data:Data)->String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private func fixture()throws->Fixture {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("dated-readback-test-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        let original=root.appendingPathComponent("original.zip"),copy=root.appendingPathComponent("copy.zip")
        let bytes=Data((0..<(2*256*1024+31)).map{UInt8(truncatingIfNeeded:$0 &* 31)})
        try bytes.write(to:original);try FileManager.default.copyItem(at:original,to:copy)
        var info=stat()
        XCTAssertEqual(lstat(original.path,&info),0)
        let node=DatedArchiveHandoff.Node(device:UInt64(truncatingIfNeeded:info.st_dev),inode:UInt64(truncatingIfNeeded:info.st_ino))
        return .init(root:root,original:original,copy:copy,bytes:bytes,
            identity:.init(bytes:Int64(bytes.count),sha256:digest(bytes)),node:node)
    }
    private func read(_ f:Fixture,_ url:URL,token:R.Token = .init(),beforeTerminal:()->Void={})throws {
        try R.testReadDisposableZIP(url,expected:f.identity,original:f.node,token:token,beforeTerminal:beforeTerminal)
    }

    func testBoundedExactCopyAndOriginalInodeRejection()throws {
        let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
        try read(f,f.copy)
        XCTAssertEqual(try Data(contentsOf:f.copy),f.bytes)
        XCTAssertThrowsError(try read(f,f.original)) {
            XCTAssertEqual($0 as? R.Failure,.notExternalSelection)
        }
        let alias=f.root.appendingPathComponent("hard-link.zip")
        try FileManager.default.linkItem(at:f.original,to:alias)
        XCTAssertThrowsError(try read(f,alias)) {
            XCTAssertEqual($0 as? R.Failure,.notExternalSelection)
        }
        XCTAssertEqual(try Data(contentsOf:f.original),f.bytes)
    }

    func testExactLengthDigestAndNonregularEntriesFailClosed()throws {
        let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
        for changed in [Data(f.bytes.dropLast()),f.bytes+Data([1])] {
            try changed.write(to:f.copy)
            XCTAssertThrowsError(try read(f,f.copy)) {XCTAssertEqual($0 as? R.Failure,.bytesMismatch)}
        }
        var changed=f.bytes;changed[changed.startIndex]^=1
        try changed.write(to:f.copy)
        XCTAssertThrowsError(try read(f,f.copy)) {XCTAssertEqual($0 as? R.Failure,.bytesMismatch)}
        let symbolic=f.root.appendingPathComponent("symbolic.zip")
        try FileManager.default.createSymbolicLink(at:symbolic,withDestinationURL:f.copy)
        XCTAssertThrowsError(try read(f,symbolic)) {XCTAssertEqual($0 as? R.Failure,.notRegularOrChanged)}
        let fifo=f.root.appendingPathComponent("pipe.zip")
        XCTAssertEqual(mkfifo(fifo.path,mode_t(0o600)),0)
        XCTAssertThrowsError(try read(f,fifo)) {XCTAssertEqual($0 as? R.Failure,.notRegularOrChanged)}
        XCTAssertEqual(try Data(contentsOf:f.original),f.bytes)
    }

    func testMutationAndSameByteReplacementAfterReadNeverBlessCachedDigest()throws {
        for replace in [false,true] {
            let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
            let displaced=f.root.appendingPathComponent("displaced.zip")
            var injectedError:Error?,triggered=false
            XCTAssertThrowsError(try read(f,f.copy,beforeTerminal:{
                do {
                    triggered=true
                    if replace {
                        try FileManager.default.moveItem(at:f.copy,to:displaced)
                        try f.bytes.write(to:f.copy)
                    } else {
                        let handle=try FileHandle(forWritingTo:f.copy);defer {try? handle.close()}
                        try handle.write(contentsOf:Data([f.bytes[f.bytes.startIndex]^1]))
                        try handle.synchronize()
                    }
                } catch {injectedError=error}
            })) {XCTAssertEqual($0 as? R.Failure,.notRegularOrChanged)}
            XCTAssertTrue(triggered);XCTAssertNil(injectedError)
            XCTAssertEqual(try Data(contentsOf:f.original),f.bytes)
            if replace {XCTAssertEqual(try Data(contentsOf:displaced),f.bytes)}
            else {XCTAssertNotEqual(try Data(contentsOf:f.copy),f.bytes)}
        }
    }

    func testParentAndRootRebindingSameFileBytesCannotQualifyCachedRead()throws {
        for rootSwap in [false,true] {
            let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
            let parent=rootSwap ? f.root:f.root.appendingPathComponent("picked-parent",isDirectory:true)
            if !rootSwap {try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:false)}
            let selected=rootSwap ? f.copy:parent.appendingPathComponent("copy.zip")
            if !rootSwap {try FileManager.default.copyItem(at:f.copy,to:selected)}
            let displaced=parent.deletingLastPathComponent().appendingPathComponent("displaced-parent-"+UUID().uuidString,isDirectory:true)
            var before=stat(),after=stat(),injectedError:Error?,triggered=false
            XCTAssertEqual(lstat(selected.path,&before),0)
            defer {
                if triggered {
                    // Only this generated synthetic alias is removed; the
                    // original generated tree is put back before disposal.
                    if FileManager.default.fileExists(atPath:parent.path) {try? FileManager.default.removeItem(at:parent)}
                    try? FileManager.default.moveItem(at:displaced,to:parent)
                }
            }
            XCTAssertThrowsError(try R.testReadDisposableZIP(selected,expected:f.identity,original:f.node,
                token:.init(),testRoot:f.root,beforeTerminal:{
                    do {
                        // The V1 final lstat/fstat could see the SAME regular
                        // file, inode and complete bytes through a replaced
                        // ancestor. Actual original parent/root ancestry is
                        // now different, so the read cannot qualify.
                        try FileManager.default.moveItem(at:parent,to:displaced)
                        triggered=true
                        try FileManager.default.createSymbolicLink(at:parent,withDestinationURL:displaced)
                        XCTAssertEqual(lstat(selected.path,&after),0)
                        XCTAssertEqual(after.st_dev,before.st_dev);XCTAssertEqual(after.st_ino,before.st_ino)
                        XCTAssertEqual(after.st_size,before.st_size);XCTAssertEqual(after.st_mode,before.st_mode)
                        XCTAssertEqual(after.st_nlink,before.st_nlink)
                        XCTAssertEqual(after.st_mtimespec.tv_sec,before.st_mtimespec.tv_sec)
                        XCTAssertEqual(after.st_mtimespec.tv_nsec,before.st_mtimespec.tv_nsec)
                        XCTAssertEqual(after.st_ctimespec.tv_sec,before.st_ctimespec.tv_sec)
                        XCTAssertEqual(after.st_ctimespec.tv_nsec,before.st_ctimespec.tv_nsec)
                        XCTAssertEqual(try Data(contentsOf:selected),f.bytes)
                    } catch {injectedError=error}
                })) {
                    let failure=$0 as? R.Failure
                    XCTAssertTrue(failure == .notRegularOrChanged || failure == .notExternalSelection)
                }
            XCTAssertTrue(triggered);XCTAssertNil(injectedError)
        }
    }

    func testCancellationBeforeAndAfterBytesNeverMatches()throws {
        let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
        let early=R.Token();early.cancel()
        XCTAssertThrowsError(try read(f,f.copy,token:early)) {XCTAssertTrue($0 is CancellationError)}
        let late=R.Token()
        XCTAssertThrowsError(try read(f,f.copy,token:late,beforeTerminal:{late.cancel()})) {XCTAssertTrue($0 is CancellationError)}
        XCTAssertEqual(try Data(contentsOf:f.copy),f.bytes)
    }

    private func artifact(_ f:Fixture,operation:UUID=UUID(),date:Date=Date(timeIntervalSince1970:100))
        ->DatedArchiveHandoff.Receipt {
        let source=DailyLocalBackup.VerifiedReceipt(version:1,identity:.init(id:"synthetic-dated-readback",
            version:1,createdAt:date,manifestBytes:100,manifestSHA256:String(repeating:"b",count:64),keyID:nil),
            innerCreatedAt:date,verifiedAt:date.addingTimeInterval(1))
        let origin=DatedArchiveHandoff.Origin(version:1,operationID:operation,sourceReceipt:source,
            portableSnapshotID:"dated-"+operation.uuidString,innerManifestSHA256:String(repeating:"c",count:64),
            archiveBytes:UInt64(f.identity.bytes),archiveSHA256:f.identity.sha256)
        func stamp(_ node:DatedArchiveHandoff.Node,_ bytes:Int64)->DatedArchiveHandoff.Stamp {
            .init(node:node,bytes:bytes,modifiedSeconds:1,modifiedNanos:0,changedSeconds:1,changedNanos:0)
        }
        // Distinct synthetic identity rows for pure gate tests only.
        return .init(version:1,origin:origin,support:.init(device:0,inode:1),directory:.init(device:0,inode:2),
            archive:stamp(f.node,f.identity.bytes),marker:stamp(.init(device:0,inode:3),100),
            markerSHA256:String(repeating:"d",count:64))
    }

    func testOneSelectionGateAndObservationCannotFollowChangedDatedReceipt()throws {
        let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
        let original=artifact(f),other=artifact(f,date:Date(timeIntervalSince1970:200))
        XCTAssertTrue(original.valid);XCTAssertTrue(other.valid)
        let request=R.Request(id:UUID(),artifact:original),next=R.Request(id:UUID(),artifact:other)
        var gate=R.Gate()
        XCTAssertTrue(gate.begin(request));XCTAssertFalse(gate.begin(next))
        XCTAssertNil(gate.take(next.id));XCTAssertEqual(gate.take(request.id),request)
        XCTAssertNil(gate.take(request.id));XCTAssertTrue(gate.begin(next))
        XCTAssertNil(gate.take(request.id));XCTAssertEqual(gate.take(next.id),next)
        let observed=R.Observation(request:request,matchedAt:Date(timeIntervalSince1970:300))
        XCTAssertTrue(observed.matches(original));XCTAssertFalse(observed.matches(other));XCTAssertFalse(observed.matches(nil))
        XCTAssertEqual(observed.date,original.date);XCTAssertEqual(observed.identity,original.identity)
        // A new picker gate/session carries no old selection or observation.
        XCTAssertNil(R.Gate().active)
    }

    func testAbsentDurableArtifactRefusesActorBeforeAnySelectedURLAccess()async throws {
        let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
        let suite="DatedReadbackTest-"+UUID().uuidString
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer {defaults.removePersistentDomain(forName:suite)}
        let actor=DailyLocalBackup(),original=artifact(f),request=R.Request(id:UUID(),artifact:artifact(f))
        do {
            _=try await actor.prepareDatedReadback(expectedOperationID:original.operationID,
                confirmedReadOnlySelection:false,supportDirectory:f.root,isolatedDefaultsSuite:suite,cancellation:.init())
            XCTFail("Consent and actual recorded artifact are required")
        } catch {XCTAssertEqual(error as? R.Failure,.staleArtifact)}
        do {
            _=try await actor.verifyDatedSelectedCopy(request,selected:f.copy,supportDirectory:f.root,
                isolatedDefaultsSuite:suite,cancellation:.init())
            XCTFail("Stale request must not read a selected file")
        } catch {XCTAssertEqual(error as? R.Failure,.staleArtifact)}
        XCTAssertNil(defaults.object(forKey:DatedArchiveHandoff.receiptKey))
        XCTAssertNil(defaults.object(forKey:ExternalBackupTransport.receiptKey))
        XCTAssertNil(defaults.object(forKey:DailyLocalBackup.verifiedReceiptKey))
        XCTAssertEqual(try Data(contentsOf:f.copy),f.bytes)
    }

    func testPublicSelectedReadDoesNotTreatAppSandboxAsExternalCopy()throws {
        let f=try fixture();defer {try? FileManager.default.removeItem(at:f.root)}
        let request=R.Request(id:UUID(),artifact:artifact(f))
        XCTAssertThrowsError(try R.readSelected(f.copy,expected:request,token:.init())) {
            let result=$0 as? R.Failure
            // Some platforms grant a local scope, others do not. Neither
            // permits an app-private synthetic file as external readback.
            XCTAssertTrue(result == .accessUnavailable || result == .notExternalSelection)
        }
        XCTAssertEqual(try Data(contentsOf:f.copy),f.bytes)
    }
}

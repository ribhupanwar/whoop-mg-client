import XCTest
@testable import Strap

/// Value/state tests only. They deliberately do not claim that a real file,
/// ZIP library, provider, protection class, or restore has been verified.
final class DatedExportIdentityContractTests: XCTestCase {
    private typealias C=DatedExportIdentityContract

    private func node(_ inode: UInt64,device: UInt64=1) -> C.Node {
        .init(device:device,inode:inode)
    }
    private func stamp(_ inode: UInt64,bytes: Int64=700,digest: String=String(repeating:"a",count:64),
        modified: Int64=10,changed: Int64=11) -> C.FileStamp {
        .init(node:node(inode),bytes:bytes,modified:.init(seconds:modified,nanoseconds:0),
            changed:.init(seconds:changed,nanoseconds:0),sha256:digest)
    }
    private func receipt(_ date: TimeInterval=1000) -> DailyLocalBackup.VerifiedReceipt {
        let captured=Date(timeIntervalSince1970:date)
        return .init(version:1,identity:.init(id:"synthetic-dated-snapshot",version:1,
            createdAt:captured,manifestBytes:100,manifestSHA256:String(repeating:"b",count:64),keyID:nil),
            innerCreatedAt:captured,verifiedAt:captured.addingTimeInterval(1))
    }
    private func copy(protected: Bool=true,excluded: Bool=true,directory: UInt64=3,
                      files override: [String:C.FileStamp]?=nil) -> C.CopyObservation {
        let files=override ?? [
            "manifest.json":stamp(10,bytes:100),
            "history.sqlite":stamp(11),
            "persisted-records.plist":stamp(12,bytes:150)
        ]
        return .init(support:node(1),reservation:node(2),directory:node(directory),
            files:files,protectionVerified:protected,backupExclusionVerified:excluded)
    }
    private let operation=UUID()
    private func creation() -> C.ArchiveCreation {
        .init(operationID:operation,partialParent:node(1),partialName:"package.partial",
            createdFile:node(4),finalParent:node(2),finalName:"dated.zip")
    }
    private func partial(inode: UInt64=4,digest: String=String(repeating:"a",count:64),
                         changed: Int64=11) -> C.ArchiveObservation {
        .init(parent:node(1),name:"package.partial",regularFile:stamp(inode,digest:digest,changed:changed))
    }
    private func final(inode: UInt64=4,digest: String=String(repeating:"a",count:64),
                       changed: Int64=12,modified: Int64=10,parent: UInt64=2) -> C.ArchiveObservation {
        .init(parent:node(parent),name:"dated.zip",regularFile:stamp(inode,digest:digest,
            modified:modified,changed:changed))
    }
    private func sealedBoundary() throws -> C.ArchiveBoundary {
        var value=try XCTUnwrap(C.ArchiveBoundary(creation:creation(),receipt:receipt()))
        XCTAssertTrue(value.sealVerifiedPartial(partial(),currentReceipt:receipt(),cancelled:false))
        return value
    }
    private func admittedBoundary() throws -> C.ArchiveBoundary {
        var value=try sealedBoundary()
        XCTAssertTrue(value.admitExclusiveRename(partial(),destination:.absent,currentReceipt:receipt(),cancelled:false))
        return value
    }
    private func publishedBoundary() throws -> C.ArchiveBoundary {
        var value=try admittedBoundary()
        XCTAssertTrue(value.observeExclusiveRename(succeeded:true,source:.absent,published:final(),
            currentReceipt:receipt(),cancelled:false))
        return value
    }

    func testScopedCopyCompletesOnlyAfterConsumerRecheckAndOwnedAbsence() throws {
        var lease=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
        XCTAssertTrue(lease.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        XCTAssertTrue(lease.recheckAfterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        XCTAssertTrue(lease.acceptCleanupObservation(support:node(1),reservation:.absent,destination:.absent,
            currentReceipt:receipt(),cancelled:false))
        XCTAssertFalse(lease.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))

        var outOfOrder=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
        XCTAssertFalse(outOfOrder.acceptCleanupObservation(support:node(1),reservation:.absent,destination:.absent,
            currentReceipt:receipt(),cancelled:false))
        XCTAssertFalse(outOfOrder.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
    }

    func testCopyAdmissionRequiresActualProtectionObservationsAndDistinctRequiredRoles() {
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(protected:false)))
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(excluded:false)))
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(directory:1)))
        var files=copy().files
        files.removeValue(forKey:"history.sqlite")
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(files:files)))
        files=copy().files
        files["history.sqlite"]=stamp(11,bytes:511)
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(files:files)))
        files=copy().files
        files["history.sqlite"]=files["manifest.json"]
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(files:files)))
        files=copy().files
        files["HISTORY.sqlite"]=stamp(13)
        XCTAssertNil(C.CopyLease(receipt:receipt(),verifiedCopy:copy(files:files)))
    }

    func testCopyReplacementChangedReceiptAndCancellationCannotRearmScope() throws {
        var changed=copy().files
        changed["history.sqlite"]=stamp(13)
        for replacement in [copy(directory:4),copy(files:changed)] {
            var lease=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
            XCTAssertTrue(lease.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
            XCTAssertFalse(lease.recheckAfterConsumer(observed:replacement,currentReceipt:receipt(),cancelled:false))
            XCTAssertFalse(lease.recheckAfterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        }
        var receiptRace=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
        XCTAssertTrue(receiptRace.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        XCTAssertFalse(receiptRace.recheckAfterConsumer(observed:copy(),currentReceipt:receipt(2000),cancelled:false))
        XCTAssertFalse(receiptRace.recheckAfterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        var cancelled=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
        cancelled.cancel()
        XCTAssertFalse(cancelled.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
    }

    func testCopyCleanupMissingObservationOrUnknownReplacementRemainsHeld() throws {
        let entries: [C.Entry] = [.present(node(2)),.present(node(77)),.unavailable]
        for entry in entries {
            var lease=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
            XCTAssertTrue(lease.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
            XCTAssertTrue(lease.recheckAfterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
            XCTAssertFalse(lease.acceptCleanupObservation(support:node(1),reservation:entry,destination:.absent,
                currentReceipt:receipt(),cancelled:false))
            XCTAssertFalse(lease.acceptCleanupObservation(support:node(1),reservation:.absent,destination:.absent,
                currentReceipt:receipt(),cancelled:false))
        }
        var lease=try XCTUnwrap(C.CopyLease(receipt:receipt(),verifiedCopy:copy()))
        XCTAssertTrue(lease.enterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        XCTAssertTrue(lease.recheckAfterConsumer(observed:copy(),currentReceipt:receipt(),cancelled:false))
        XCTAssertFalse(lease.acceptCleanupObservation(support:node(88),reservation:.absent,destination:.absent,
            currentReceipt:receipt(),cancelled:false))
    }

    func testArchiveSuccessfulRenameAllowsCtimeChangeButPreservesSameFileAndVerifiedBytes() throws {
        var value=try publishedBoundary()
        let proof=try XCTUnwrap(value.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:false))
        XCTAssertEqual(proof.operationID,operation)
        XCTAssertEqual(proof.receipt,receipt())
        XCTAssertEqual(proof.published,final())
        XCTAssertNil(value.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:false))
    }

    func testArchiveOriginalCreatorIdentityCannotBeReplacedBeforePartialSeal() throws {
        var value=try XCTUnwrap(C.ArchiveBoundary(creation:creation(),receipt:receipt()))
        // Identical bytes at the right path but from a different created inode.
        XCTAssertFalse(value.sealVerifiedPartial(partial(inode:99),currentReceipt:receipt(),cancelled:false))
        XCTAssertFalse(value.sealVerifiedPartial(partial(),currentReceipt:receipt(),cancelled:false))
        var outOfOrder=try XCTUnwrap(C.ArchiveBoundary(creation:creation(),receipt:receipt()))
        XCTAssertFalse(outOfOrder.admitExclusiveRename(partial(),destination:.absent,
            currentReceipt:receipt(),cancelled:false))
    }

    func testArchiveRenameRequiresFrozenPartialAndActualExclusiveResult() throws {
        let destinations: [C.Entry] = [.unavailable,.present(node(4)),.present(node(99))]
        for destination in destinations {
            var value=try sealedBoundary()
            XCTAssertFalse(value.admitExclusiveRename(partial(),destination:destination,
                currentReceipt:receipt(),cancelled:false))
            XCTAssertFalse(value.admitExclusiveRename(partial(),destination:.absent,
                currentReceipt:receipt(),cancelled:false))
        }
        var changedPartial=try sealedBoundary()
        XCTAssertFalse(changedPartial.admitExclusiveRename(partial(digest:String(repeating:"c",count:64)),
            destination:.absent,currentReceipt:receipt(),cancelled:false))
        var failed=try admittedBoundary()
        XCTAssertFalse(failed.observeExclusiveRename(succeeded:false,source:.present(node(4)),
            published:final(),currentReceipt:receipt(),cancelled:false))
        var unknownSource=try admittedBoundary()
        XCTAssertFalse(unknownSource.observeExclusiveRename(succeeded:true,source:.unavailable,
            published:final(),currentReceipt:receipt(),cancelled:false))
        for substitute in [final(inode:99),final(digest:String(repeating:"c",count:64)),
                           final(modified:88),final(parent:9)] {
            var value=try admittedBoundary()
            XCTAssertFalse(value.observeExclusiveRename(succeeded:true,source:.absent,published:substitute,
                currentReceipt:receipt(),cancelled:false))
        }
    }

    func testArchiveSubstitutionAfterPackageCannotMintNewIdentityOrRearm() throws {
        for substitute in [final(inode:99),final(digest:String(repeating:"c",count:64)),
                           final(changed:13),final(parent:9)] {
            var value=try publishedBoundary()
            XCTAssertNil(value.finishAfterCallbacks(substitute,currentReceipt:receipt(),cancelled:false))
            XCTAssertNil(value.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:false))
        }
        var receiptRace=try publishedBoundary()
        XCTAssertNil(receiptRace.finishAfterCallbacks(final(),currentReceipt:receipt(2000),cancelled:false))
        XCTAssertNil(receiptRace.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:false))
        var cancelled=try publishedBoundary()
        XCTAssertNil(cancelled.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:true))
        XCTAssertNil(cancelled.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:false))
    }

    func testArchiveCancellationRemainsTerminalAtEveryBoundary() throws {
        var reserved=try XCTUnwrap(C.ArchiveBoundary(creation:creation(),receipt:receipt()))
        reserved.cancel()
        XCTAssertFalse(reserved.sealVerifiedPartial(partial(),currentReceipt:receipt(),cancelled:false))
        var sealed=try sealedBoundary()
        XCTAssertFalse(sealed.admitExclusiveRename(partial(),destination:.absent,currentReceipt:receipt(),cancelled:true))
        XCTAssertFalse(sealed.admitExclusiveRename(partial(),destination:.absent,currentReceipt:receipt(),cancelled:false))
        var admitted=try admittedBoundary()
        admitted.cancel()
        XCTAssertFalse(admitted.observeExclusiveRename(succeeded:true,source:.absent,published:final(),
            currentReceipt:receipt(),cancelled:false))
        var published=try publishedBoundary()
        published.cancel()
        XCTAssertNil(published.finishAfterCallbacks(final(),currentReceipt:receipt(),cancelled:false))
    }
}

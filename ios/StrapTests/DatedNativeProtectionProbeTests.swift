import XCTest
import Darwin
@testable import Strap

/// Actual empty native metadata observations on disposable directories.
/// No simulated success is granted when the current simulator or device
/// cannot establish Complete protection and backup exclusion.
final class DatedNativeProtectionProbeTests:XCTestCase {
    private typealias P=DatedNativeProtectionProbe
    private func root()throws->URL {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("dated-empty-probe-test-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        return root
    }
    private func names(_ root:URL)throws->Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath:root.path))
    }

    func testPrecancelledProbeDoesNotCreateAnything()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let sentinel=root.appendingPathComponent("keep")
        let data=Data("synthetic independent bytes".utf8);try data.write(to:sentinel)
        let token=P.Token();token.cancel()
        XCTAssertEqual(P.testDisposableReadiness(support:root,token:token),
            .init(stage:.cancelled,cleanup:.noneNeeded))
        XCTAssertEqual(try names(root),["keep"]);XCTAssertEqual(try Data(contentsOf:sentinel),data)
    }

    func testActualEmptyNativeProbeReportsStageAndOnlyOwnedEmptyCleanup()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let sentinel=root.appendingPathComponent("keep")
        let data=Data("synthetic independent bytes".utf8);try data.write(to:sentinel)
        let report=P.testDisposableReadiness(support:root,token:.init())
        XCTAssertEqual(try Data(contentsOf:sentinel),data)
        XCTAssertFalse(report.message.contains(root.path))
        if report.qualified {
            XCTAssertEqual(report.stage,.qualified);XCTAssertEqual(report.cleanup,.removedOwnedEmptyProbe)
            XCTAssertEqual(try names(root),["keep"])
        } else {
            // A real simulator metadata mismatch is a refusal, not a pass
            // by changing the physical requirements. Cleanup may retain
            // an uncertain but empty derived probe, never discard siblings.
            XCTAssertTrue(report.stage != .qualified || report.cleanup == .notConfirmed)
            if report.cleanup == .removedOwnedEmptyProbe || report.cleanup == .noneNeeded {
                XCTAssertEqual(try names(root),["keep"])
            } else {
                let retained=try names(root).subtracting(["keep"])
                XCTAssertLessThanOrEqual(retained.count,1)
                for name in retained {
                    XCTAssertTrue(name.hasPrefix(".dated-protection-probe-"))
                    let dir=root.appendingPathComponent(name,isDirectory:true)
                    for file in try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) {
                        XCTAssertEqual(file.lastPathComponent,"empty")
                        XCTAssertEqual(try Data(contentsOf:file).count,0)
                    }
                }
            }
        }
    }

    func testSymlinkSupportNeverAdoptedOrTouched()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let real=root.appendingPathComponent("real",isDirectory:true)
        let alias=root.appendingPathComponent("alias",isDirectory:true)
        try FileManager.default.createDirectory(at:real,withIntermediateDirectories:false)
        let sentinel=real.appendingPathComponent("keep"),data=Data("retained".utf8)
        try data.write(to:sentinel)
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:real)
        XCTAssertEqual(P.testDisposableReadiness(support:alias,token:.init()),
            .init(stage:.privateStorageUnavailable,cleanup:.noneNeeded))
        XCTAssertEqual(try names(real),["keep"]);XCTAssertEqual(try Data(contentsOf:sentinel),data)
    }

    func testHeldOriginalRegularFDPostUnlinkDistinguishesPathAbsence()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let original=root.appendingPathComponent("empty")
        let moved=root.appendingPathComponent("moved-empty")
        let fd=open(original.path,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW,mode_t(0o600))
        XCTAssertGreaterThanOrEqual(fd,0)
        guard fd>=0 else {return}
        defer {close(fd)}
        var expected=stat()
        XCTAssertEqual(fstat(fd,&expected),0);XCTAssertEqual(expected.st_nlink,1)
        try FileManager.default.moveItem(at:original,to:moved)
        let substitute=open(original.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,mode_t(0o600))
        XCTAssertGreaterThanOrEqual(substitute,0)
        guard substitute>=0 else {return}
        close(substitute)
        // Both entries are synthetic. Removing the substitute proves why
        // path ENOENT alone cannot attest removal of the held original.
        XCTAssertEqual(unlink(original.path),0)
        XCTAssertFalse(FileManager.default.fileExists(atPath:original.path))
        XCTAssertFalse(P.testOriginalUnlinked(fd,expected:expected,directory:false))
        XCTAssertEqual(unlink(moved.path),0)
        XCTAssertTrue(P.testOriginalUnlinked(fd,expected:expected,directory:false))
    }

    func testHeldOriginalDirectoryPostRemoveEitherObservesZeroLinkOrHolds()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let original=root.appendingPathComponent("empty-dir",isDirectory:true)
        let moved=root.appendingPathComponent("moved-dir",isDirectory:true)
        try FileManager.default.createDirectory(at:original,withIntermediateDirectories:false)
        let fd=open(original.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd,0)
        guard fd>=0 else {return}
        defer {close(fd)}
        var expected=stat(),after=stat()
        XCTAssertEqual(fstat(fd,&expected),0)
        try FileManager.default.moveItem(at:original,to:moved)
        try FileManager.default.createDirectory(at:original,withIntermediateDirectories:false)
        XCTAssertEqual(rmdir(original.path),0)
        XCTAssertFalse(FileManager.default.fileExists(atPath:original.path))
        XCTAssertFalse(P.testOriginalUnlinked(fd,expected:expected,directory:true))
        XCTAssertEqual(rmdir(moved.path),0)
        // Do not guess a Darwin/APFS link-count implementation. If this
        // native filesystem cannot observe zero on the original held FD,
        // the production cleanup remains unconfirmed.
        let rc=fstat(fd,&after)
        let observed=rc==0 && after.st_dev==expected.st_dev && after.st_ino==expected.st_ino
            && (after.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR)
            && after.st_uid==geteuid() && after.st_nlink==0
        XCTAssertEqual(P.testOriginalUnlinked(fd,expected:expected,directory:true),observed)
        print("Empty-probe held directory removal: "+(observed ? "zero-link observed":"unconfirmed"))
    }

    #if targetEnvironment(simulator)
    func testUnexpectedEmptyDerivedEntryNeverRemovedOrBlessed()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let sentinel=root.appendingPathComponent("keep"),data=Data("same".utf8)
        try data.write(to:sentinel)
        let report=P.testDisposableReadiness(support:root,token:.init(),unexpectedTestEntry:true)
        XCTAssertFalse(report.qualified);XCTAssertEqual(report.cleanup,.notConfirmed)
        let retained=try names(root).subtracting(["keep"])
        XCTAssertEqual(retained.count,1)
        let name=try XCTUnwrap(retained.first)
        XCTAssertTrue(name.hasPrefix(".dated-protection-probe-"))
        let directory=root.appendingPathComponent(name,isDirectory:true)
        let unknown=directory.appendingPathComponent("unexpected-empty-test")
        XCTAssertTrue(FileManager.default.fileExists(atPath:unknown.path))
        XCTAssertEqual(try Data(contentsOf:unknown).count,0)
        XCTAssertEqual(try Data(contentsOf:sentinel),data)
    }
    #endif
}

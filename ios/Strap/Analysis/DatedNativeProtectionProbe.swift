import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Actual native metadata readiness on newly-created EMPTY private nodes.
/// There is no repository, receipt, defaults, source read, or simulated
/// protection grant here. A successful probe is only a point-in-time
/// readiness observation; real dated export still verifies every own node.
enum DatedNativeProtectionProbe {
    typealias Token=ChunkedBackupRepository.ReceiptProofCancellation
    enum Stage:String,Equatable,Sendable {
        case qualified,unsupported,privateStorageUnavailable, directoryReservation, fileReservation
        case directoryExclusionSet,directoryProtectionSet,directoryProtectionRead,directoryExclusionRead
        case directoryProtectionMismatch,directoryExclusionMismatch
        case fileExclusionSet,fileProtectionSet,fileProtectionRead,fileExclusionRead
        case fileProtectionMismatch,fileExclusionMismatch
        case bindingChanged,cancelled
    }
    enum Cleanup:String,Equatable,Sendable {
        case noneNeeded,removedOwnedEmptyProbe,notConfirmed
    }
    struct Report:Equatable,Sendable {
        let stage:Stage
        let cleanup:Cleanup
        var qualified:Bool {stage == .qualified && cleanup == .removedOwnedEmptyProbe}
        var message:String {
            if qualified {
                return "Empty native private-file readiness passed. This is not backup verification; actual dated export still checks each private file."
            }
            if cleanup == .notConfirmed {
                return "Empty native readiness: "+stage.rawValue+". Probe cleanup could not be confirmed; no unknown entries were authorized for cleanup. No backup data was read."
            }
            return "Empty native private-file readiness did not pass: "+stage.rawValue+". No backup data was read."
        }
    }
    private struct Failed:Error {let stage:Stage}
    private struct Node:Equatable {
        let dev:UInt64,ino:UInt64
        init(_ value:stat) {
            dev=UInt64(truncatingIfNeeded:value.st_dev);ino=UInt64(truncatingIfNeeded:value.st_ino)
        }
    }
    private struct Stamp:Equatable {
        let node:Node
        let mode:mode_t,links:UInt64,size:Int64
        let msec:Int64,mnano:Int64,csec:Int64,cnano:Int64
        init?(_ value:stat,directory:Bool) {
            guard (value.st_mode & mode_t(S_IFMT))==mode_t(directory ? S_IFDIR:S_IFREG),
                  (value.st_mode & mode_t(0o777))==mode_t(directory ? 0o700:0o600),
                  value.st_uid==geteuid(),directory || (value.st_nlink==1 && value.st_size==0),
                  let bytes=Int64(exactly:value.st_size),bytes>=0 else {return nil}
            node=Node(value);mode=value.st_mode;links=UInt64(value.st_nlink);size=bytes
            #if canImport(Darwin)
            msec=Int64(value.st_mtimespec.tv_sec);mnano=Int64(value.st_mtimespec.tv_nsec)
            csec=Int64(value.st_ctimespec.tv_sec);cnano=Int64(value.st_ctimespec.tv_nsec)
            #else
            msec=Int64(value.st_mtim.tv_sec);mnano=Int64(value.st_mtim.tv_nsec)
            csec=Int64(value.st_ctim.tv_sec);cnano=Int64(value.st_ctim.tv_nsec)
            #endif
        }
    }
    private static let fileName="empty"

    /// Positive postcondition on the original still-held descriptor, not
    /// just absence of its old pathname. POSIX unlink removes one link; any
    /// surviving link or unavailable native report holds cleanup. A removed
    /// directory must also give an actual zero-link original descriptor;
    /// if its filesystem cannot establish this, report cleanup unconfirmed.
    private static func originalUnlinked(_ fd:Int32,expected:Node,directory:Bool)->Bool {
        var held=stat()
        guard fstat(fd,&held)==0,Node(held)==expected,
              (held.st_mode & mode_t(S_IFMT))==mode_t(directory ? S_IFDIR:S_IFREG),
              held.st_uid==geteuid(),held.st_nlink==0,
              directory || held.st_size==0 else {return false}
        return true
    }

    private static func stop(_ token:Token)throws {
        if token.isCancelled {throw Failed(stage:.cancelled)}
    }

    private final class Scope {
        let support:URL,parentFD:Int32,parentNode:Node
        let name=".dated-protection-probe-"+UUID().uuidString
        var directoryURL:URL {support.appendingPathComponent(name,isDirectory:true)}
        var fileURL:URL {directoryURL.appendingPathComponent(DatedNativeProtectionProbe.fileName)}
        private var dirFD:Int32?,fileFD:Int32?
        private var createdDirectory=false,createdFile=false
        private var knownDirectory:Stamp?,knownFile:Stamp?

        init(support:URL)throws {
            guard support.isFileURL else {throw Failed(stage:.privateStorageUnavailable)}
            let fd=open(support.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
            guard fd>=0 else {throw Failed(stage:.privateStorageUnavailable)}
            var held=stat(),path=stat()
            guard fstat(fd,&held)==0,lstat(support.path,&path)==0,
                  (held.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
                  (path.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
                  held.st_uid==geteuid(),Node(held)==Node(path)
            else {close(fd);throw Failed(stage:.privateStorageUnavailable)}
            self.support=support;parentFD=fd;parentNode=Node(held)
        }
        deinit {
            if let fileFD {close(fileFD)}
            if let dirFD {close(dirFD)}
            close(parentFD)
        }
        private func requireParent()throws {
            var held=stat(),path=stat()
            guard fstat(parentFD,&held)==0,lstat(support.path,&path)==0,
                  (held.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
                  (path.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
                  Node(held)==parentNode,Node(path)==parentNode
            else {throw Failed(stage:.bindingChanged)}
        }
        private func observed(_ directory:Bool)throws->Stamp {
            try requireParent()
            guard let dirFD else {throw Failed(stage:.bindingChanged)}
            var held=stat(),entry=stat(),path=stat()
            guard fstat(dirFD,&held)==0,name.withCString({fstatat(parentFD,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                  lstat(directoryURL.path,&path)==0,let d=Stamp(held,directory:true),
                  Stamp(entry,directory:true)==d,Stamp(path,directory:true)==d,
                  knownDirectory.map({$0.node==d.node}) ?? true
            else {throw Failed(stage:.bindingChanged)}
            if directory {return d}
            guard let fileFD,fstat(fileFD,&held)==0,
                  DatedNativeProtectionProbe.fileName.withCString({fstatat(dirFD,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                  lstat(fileURL.path,&path)==0,let f=Stamp(held,directory:false),
                  Stamp(entry,directory:false)==f,Stamp(path,directory:false)==f,
                  knownFile.map({$0.node==f.node}) ?? true
            else {throw Failed(stage:.bindingChanged)}
            return f
        }
        private func requireKnown(_ directory:Bool)throws {
            guard let expected=(directory ? knownDirectory:knownFile),try observed(directory)==expected
            else {throw Failed(stage:.bindingChanged)}
            if !directory {guard let knownDirectory,try observed(true)==knownDirectory
                else {throw Failed(stage:.bindingChanged)}}
        }
        private func names()throws->Set<Data> {
            guard let dirFD else {throw Failed(stage:.bindingChanged)}
            let enumerationFD=openat(dirFD,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
            guard enumerationFD>=0 else {throw Failed(stage:.bindingChanged)}
            guard let stream=fdopendir(enumerationFD) else {close(enumerationFD);throw Failed(stage:.bindingChanged)}
            defer {closedir(stream)}
            var result=Set<Data>()
            while true {
                errno=0
                guard let entry=readdir(stream) else {
                    guard errno==0 else {throw Failed(stage:.bindingChanged)}
                    return result
                }
                let item=withUnsafeBytes(of:&entry.pointee.d_name){Data($0.prefix(while:{$0 != 0}))}
                if item==Data(".".utf8) || item==Data("..".utf8) {continue}
                // Only the single expected empty file is ever admitted.
                guard result.count<1,item==Data(DatedNativeProtectionProbe.fileName.utf8),
                      result.insert(item).inserted else {throw Failed(stage:.bindingChanged)}
            }
        }

        func reserveDirectory()throws {
            try requireParent()
            guard name.withCString({mkdirat(parentFD,$0,mode_t(0o700))})==0
            else {throw Failed(stage:.directoryReservation)}
            createdDirectory=true
            // Immediately bind the original created entry and retained FD.
            // If pinning fails, nothing unknown will be removed.
            var entry=stat(),held=stat()
            guard name.withCString({fstatat(parentFD,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                  let created=Stamp(entry,directory:true) else {throw Failed(stage:.bindingChanged)}
            let fd=name.withCString{openat(parentFD,$0,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)}
            guard fd>=0 else {throw Failed(stage:.bindingChanged)}
            dirFD=fd
            guard fstat(fd,&held)==0,Stamp(held,directory:true)==created,
                  try observed(true)==created,try names().isEmpty
            else {throw Failed(stage:.bindingChanged)}
            knownDirectory=created
        }

        func reserveFile()throws {
            try requireKnown(true)
            guard let dirFD,try names().isEmpty else {throw Failed(stage:.bindingChanged)}
            let fd=DatedNativeProtectionProbe.fileName.withCString{
                openat(dirFD,$0,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_NONBLOCK,mode_t(0o600))
            }
            guard fd>=0 else {throw Failed(stage:.fileReservation)}
            fileFD=fd;createdFile=true
            var held=stat()
            guard fstat(fd,&held)==0,let created=Stamp(held,directory:false),
                  try observed(false)==created else {throw Failed(stage:.bindingChanged)}
            // The only authorized directory stamp change is this exact
            // original exclusive empty-file creation. Observe its held node
            // immediately, before any other operation.
            knownFile=created
            knownDirectory=try observed(true)
            try requireKnown(false)
        }

        #if os(iOS)
        func checkMetadata(directory:Bool,token:Token)throws {
            let url=directory ? directoryURL:fileURL
            let setExclusion:Stage=directory ? .directoryExclusionSet:.fileExclusionSet
            let setProtection:Stage=directory ? .directoryProtectionSet:.fileProtectionSet
            // Same actual Foundation set/readback sequence as dated export.
            // Enroll stamp transitions only immediately after each exact own
            // metadata operation. An error with unknown changed stamp holds.
            func mutate(_ stage:Stage,_ work:()throws->Void)throws {
                try DatedNativeProtectionProbe.stop(token);try requireKnown(directory)
                do {try work()} catch {throw Failed(stage:stage)}
                let next=try observed(directory)
                if directory {knownDirectory=next} else {knownFile=next}
                try requireKnown(directory);try DatedNativeProtectionProbe.stop(token)
            }
            try mutate(setExclusion) {
                var fresh=URL(fileURLWithPath:url.path,isDirectory:directory)
                var values=URLResourceValues();values.isExcludedFromBackup=true
                try fresh.setResourceValues(values)
            }
            try mutate(setProtection) {
                try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
            }
            try verifyMetadata(directory:directory,token:token)
        }

        func verifyMetadata(directory:Bool,token:Token)throws {
            let url=directory ? directoryURL:fileURL
            let readProtection:Stage=directory ? .directoryProtectionRead:.fileProtectionRead
            let readExclusion:Stage=directory ? .directoryExclusionRead:.fileExclusionRead
            let mismatchedProtection:Stage=directory ? .directoryProtectionMismatch:.fileProtectionMismatch
            let mismatchedExclusion:Stage=directory ? .directoryExclusionMismatch:.fileExclusionMismatch
            try requireKnown(directory)
            let value:Any?
            do {value=try FileManager.default.attributesOfItem(atPath:url.path)[.protectionKey]}
            catch {throw Failed(stage:readProtection)}
            try requireKnown(directory);try DatedNativeProtectionProbe.stop(token)
            let excluded:Bool?
            do {excluded=try URL(fileURLWithPath:url.path,isDirectory:directory).resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup}
            catch {throw Failed(stage:readExclusion)}
            try requireKnown(directory);try DatedNativeProtectionProbe.stop(token)
            guard (value as? FileProtectionType)==FileProtectionType.complete
                    || (value as? String)==FileProtectionType.complete.rawValue
            else {throw Failed(stage:mismatchedProtection)}
            guard excluded==true else {throw Failed(stage:mismatchedExclusion)}
        }
        #endif

        #if DEBUG && targetEnvironment(simulator)
        // Deny-only fault in a disposable test scope. No metadata grant.
        func insertUnexpectedEmptyTestEntry()throws {
            try requireKnown(true)
            guard let dirFD else {throw Failed(stage:.bindingChanged)}
            let fd="unexpected-empty-test".withCString{
                openat(dirFD,$0,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_NONBLOCK,mode_t(0o600))
            }
            guard fd>=0 else {throw Failed(stage:.bindingChanged)}
            close(fd)
            // Never enroll this unrecognized entry or its changed stamp.
        }
        #endif

        /// Only exact originally observed empty artifacts, no recursive
        /// removal, no pathname re-adoption. Unknown or changed identity,
        /// contents, stamp or unlink postcondition leaves cleanup held. The
        /// app-private exclusive scope has no arbitrary callbacks at removal;
        /// this does not claim atomic resistance to malicious cross-process
        /// pathname swaps between separate native syscalls.
        func cleanup()->Cleanup {
            guard createdDirectory else {return .noneNeeded}
            do {
                try requireKnown(true)
                guard let dirFD else {throw Failed(stage:.bindingChanged)}
                if createdFile {
                    try requireKnown(false)
                    guard let fileFD,let original=knownFile,
                          try names()==[Data(DatedNativeProtectionProbe.fileName.utf8)]
                    else {throw Failed(stage:.bindingChanged)}
                    try requireKnown(false)
                    guard DatedNativeProtectionProbe.fileName.withCString({unlinkat(dirFD,$0,0)})==0
                    else {throw Failed(stage:.bindingChanged)}
                    var entry=stat()
                    guard DatedNativeProtectionProbe.fileName.withCString({fstatat(dirFD,$0,&entry,AT_SYMLINK_NOFOLLOW)}) != 0,
                          errno==ENOENT,
                          DatedNativeProtectionProbe.originalUnlinked(fileFD,expected:original.node,directory:false)
                    else {throw Failed(stage:.bindingChanged)}
                    // Adopt only the directory stamp immediately after our
                    // exact unlink; the file entry can never be re-enrolled.
                    knownDirectory=try observed(true)
                    createdFile=false;knownFile=nil
                }
                try requireKnown(true)
                guard let original=knownDirectory,try names().isEmpty else {throw Failed(stage:.bindingChanged)}
                try requireKnown(true)
                guard name.withCString({unlinkat(parentFD,$0,AT_REMOVEDIR)})==0
                else {throw Failed(stage:.bindingChanged)}
                var entry=stat()
                guard name.withCString({fstatat(parentFD,$0,&entry,AT_SYMLINK_NOFOLLOW)}) != 0,errno==ENOENT,
                      lstat(directoryURL.path,&entry) != 0,errno==ENOENT,
                      DatedNativeProtectionProbe.originalUnlinked(dirFD,expected:original.node,directory:true)
                else {throw Failed(stage:.bindingChanged)}
                try requireParent()
                return .removedOwnedEmptyProbe
            } catch {return .notConfirmed}
        }
    }

    static func run(token:Token)->Report {
        guard let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
        else {return .init(stage:.privateStorageUnavailable,cleanup:.noneNeeded)}
        return run(support:support,token:token,unexpectedTestEntry:false)
    }
    private static func run(support:URL,token:Token,unexpectedTestEntry:Bool)->Report {
        #if os(iOS)
        if token.isCancelled {return .init(stage:.cancelled,cleanup:.noneNeeded)}
        let scope:Scope
        do {scope=try Scope(support:support)}
        catch {return .init(stage:.privateStorageUnavailable,cleanup:.noneNeeded)}
        var stage=Stage.qualified
        do {
            try stop(token);try scope.reserveDirectory()
            #if DEBUG && targetEnvironment(simulator)
            if unexpectedTestEntry {
                // Deterministic denial before any metadata operation, using
                // only the generated empty test scope. Native success cannot
                // be fabricated and no unrecognized entry is enrolled.
                try scope.insertUnexpectedEmptyTestEntry()
                throw Failed(stage:.bindingChanged)
            }
            #endif
            try scope.checkMetadata(directory:true,token:token)
            try stop(token);try scope.reserveFile()
            try scope.checkMetadata(directory:false,token:token)
            // Freshly re-read both original empty nodes after all metadata
            // operations, just as the real dated writer does. No backup read.
            try scope.verifyMetadata(directory:true,token:token)
            try scope.verifyMetadata(directory:false,token:token)
            try stop(token)
        } catch let failed as Failed {stage=failed.stage}
        catch {stage = .bindingChanged}
        let cleanup=scope.cleanup()
        if token.isCancelled && stage == .qualified {stage = .cancelled}
        return .init(stage:stage,cleanup:cleanup)
        #else
        return .init(stage:.unsupported,cleanup:.noneNeeded)
        #endif
    }

    #if DEBUG
    /// Tests exercise only original-FD removal observations from their own
    /// synthetic empty artifacts. This cannot authorize a path or remove one.
    static func testOriginalUnlinked(_ fd:Int32,expected:stat,directory:Bool)->Bool {
        originalUnlinked(fd,expected:Node(expected),directory:directory)
    }
    static func testDisposableReadiness(support:URL,token:Token,unexpectedTestEntry:Bool=false)->Report {
        // Test roots are disposable temporary directories, not app support.
        let root=FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let path=support.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard path.count>root.count,path.starts(with:root) else {
            return .init(stage:.privateStorageUnavailable,cleanup:.noneNeeded)
        }
        return run(support:support,token:token,unexpectedTestEntry:unexpectedTestEntry)
    }
    #endif
}

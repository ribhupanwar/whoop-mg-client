import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Readback of the exact user-selected saved copy, not an export, restore,
/// delivery receipt, current backup or off-device availability assertion.
/// No provider URL, bookmark, credential, external receipt or path persists.
enum DatedExternalReadback {
    typealias Token=ChunkedBackupRepository.ReceiptProofCancellation

    enum Failure:Error,Equatable {
        case accessUnavailable,notExternalSelection,notRegularOrChanged,bytesMismatch,staleArtifact
        var message:String {
            switch self {
            case .accessUnavailable: return "Files did not grant a complete read. Select the saved ZIP again."
            case .notExternalSelection: return "Select the saved ZIP outside STRAP's own private storage, not the original local preparation."
            case .notRegularOrChanged: return "The selected ZIP was unavailable or changed during reading. No copy was verified."
            case .bytesMismatch: return "The selected ZIP does not match the exact older dated package. Nothing was restored or deleted."
            case .staleArtifact: return "The local dated preparation changed or is unavailable. No copy was verified."
            }
        }
    }

    struct Request:Identifiable,Equatable,Sendable {
        let id:UUID
        let artifact:DatedArchiveHandoff.Receipt
    }

    /// Exactly one presented selection may be consumed; late delegate or
    /// teardown must never complete a different user request.
    struct Gate {
        private(set) var active:Request?
        mutating func begin(_ request:Request)->Bool {
            guard active==nil,request.artifact.valid else {return false}
            active=request;return true
        }
        mutating func take(_ id:UUID)->Request? {
            guard let active,active.id==id else {return nil}
            self.active=nil;return active
        }
    }

    /// In-memory observation only, bound to this previously verified local
    /// artifact. It says which exact bytes were read at one time; not that
    /// a provider stored them permanently or another device can access them.
    struct Observation:Equatable,Sendable {
        let request:Request
        let matchedAt:Date
        var date:Date {request.artifact.date}
        var identity:ExternalBackupTransport.Identity {request.artifact.identity}
        func matches(_ receipt:DatedArchiveHandoff.Receipt?)->Bool {
            receipt==request.artifact && request.artifact.valid
        }
    }

    private struct FileStamp:Equatable {
        let node:DatedArchiveHandoff.Node
        let bytes:Int64
        let mode:mode_t,links:UInt64
        let modifiedSeconds:Int64,modifiedNanos:Int64,changedSeconds:Int64,changedNanos:Int64
        init?(_ value:stat) {
            guard (value.st_mode & mode_t(S_IFMT))==mode_t(S_IFREG),value.st_nlink>0,
                  let count=Int64(exactly:value.st_size),count>0 else {return nil}
            node = .init(device:UInt64(truncatingIfNeeded:value.st_dev),inode:UInt64(truncatingIfNeeded:value.st_ino))
            guard node.valid else {return nil}
            bytes=count;mode=value.st_mode;links=UInt64(value.st_nlink)
            #if canImport(Darwin)
            modifiedSeconds=Int64(value.st_mtimespec.tv_sec);modifiedNanos=Int64(value.st_mtimespec.tv_nsec)
            changedSeconds=Int64(value.st_ctimespec.tv_sec);changedNanos=Int64(value.st_ctimespec.tv_nsec)
            #else
            modifiedSeconds=Int64(value.st_mtim.tv_sec);modifiedNanos=Int64(value.st_mtim.tv_nsec)
            changedSeconds=Int64(value.st_ctim.tv_sec);changedNanos=Int64(value.st_ctim.tv_nsec)
            #endif
        }
    }

    private static let bufferBytes=256*1024
    private static func stop(_ token:Token)throws {
        if token.isCancelled {throw CancellationError()}
    }

    private enum PathPolicy {
        case external
        #if DEBUG
        case disposable(root:URL)
        #endif
    }

    /// Exact spelling/canonical path and the actual known app-container
    /// nodes. Path-prefix tests alone cannot qualify an external selection.
    private struct Location:Equatable {
        let lexical:[String],canonical:[String],canonicalPath:String
        let forbidden:[DatedArchiveHandoff.Node]
        let allowedRoot:DatedArchiveHandoff.Node?
        let name:String
    }

    private static func node(_ info:stat)->DatedArchiveHandoff.Node {
        .init(device:UInt64(truncatingIfNeeded:info.st_dev),inode:UInt64(truncatingIfNeeded:info.st_ino))
    }
    private static func directoryNode(_ info:stat)->DatedArchiveHandoff.Node? {
        guard (info.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),node(info).valid else {return nil}
        return node(info)
    }

    private static func location(_ url:URL,policy:PathPolicy)throws->Location {
        guard url.isFileURL,url.pathExtension.lowercased()=="zip" else {throw Failure.notExternalSelection}
        let lexical=url.standardizedFileURL.pathComponents
        let canonicalURL=url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let canonical=canonicalURL.pathComponents
        guard lexical.first=="/",canonical.first=="/",canonical.count>=3,canonical.count<=128,
              canonical.dropFirst().allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."
                && !$0.contains("/") && !$0.utf8.contains(0) && $0.utf8.count<=255}),
              let name=canonical.last else {throw Failure.notExternalSelection}
        switch policy {
        case .external:
            let fm=FileManager.default
            let home=URL(fileURLWithPath:NSHomeDirectory(),isDirectory:true)
            var roots:[(URL,Bool)]=[(home,true)]
            roots += fm.urls(for:.applicationSupportDirectory,in:.userDomainMask).map{($0,false)}
            roots += fm.urls(for:.documentDirectory,in:.userDomainMask).map{($0,false)}
            roots.append((fm.temporaryDirectory,true))
            #if os(iOS)
            if let shared=fm.containerURL(forSecurityApplicationGroupIdentifier:"group.com.ribhupanwar.strap") {
                roots.append((shared,true))
            }
            #endif
            var forbidden=[DatedArchiveHandoff.Node]()
            for (root,required) in roots {
                let ordinary=root.standardizedFileURL.pathComponents
                let resolved=root.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
                guard !lexical.starts(with:ordinary),!canonical.starts(with:resolved.pathComponents)
                else {throw Failure.notExternalSelection}
                var info=stat()
                if lstat(resolved.path,&info)==0 {
                    guard let observed=directoryNode(info) else {throw Failure.accessUnavailable}
                    if !forbidden.contains(observed) {forbidden.append(observed)}
                } else if required || errno != ENOENT {
                    // Home and any available known shared container must be
                    // observable; an optional not-yet-existing subfolder
                    // cannot turn a lexical exclusion into authority.
                    throw Failure.accessUnavailable
                }
            }
            return .init(lexical:lexical,canonical:canonical,canonicalPath:canonicalURL.path,
                forbidden:forbidden,allowedRoot:nil,name:name)
        #if DEBUG
        case .disposable(let root):
            // Tests use only a newly generated temp subtree and never grant
            // an external observation or substitute a real Files scope.
            let tmp=FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            let ordinary=root.standardizedFileURL.pathComponents
            let resolved=root.standardizedFileURL.resolvingSymlinksInPath()
            var info=stat()
            guard resolved.pathComponents.count>tmp.count,resolved.pathComponents.starts(with:tmp),
                  lexical.count>ordinary.count,lexical.starts(with:ordinary),
                  canonical.count>resolved.pathComponents.count,canonical.starts(with:resolved.pathComponents),
                  lstat(root.path,&info)==0,let admitted=directoryNode(info)
            else {throw Failure.notExternalSelection}
            return .init(lexical:lexical,canonical:canonical,canonicalPath:canonicalURL.path,
                forbidden:[],allowedRoot:admitted,name:name)
        #endif
        }
    }

    /// No pathname ancestry is trusted just because a final open used
    /// O_NOFOLLOW. Walk actual canonical directory entries through retained
    /// no-follow descriptors and keep the exact resulting parent FD. If a
    /// provider grants the file but denies an ancestor, HOLD rather than
    /// weaken the proof. No directory inventory or unrelated file is read.
    private final class PinnedParent {
        let url:URL
        private let policy:PathPolicy
        private let expected:Location
        private let chain:[DatedArchiveHandoff.Node]
        private let fd:Int32

        init(_ url:URL,policy:PathPolicy)throws {
            let location=try DatedExternalReadback.location(url,policy:policy)
            let (parent,nodes)=try Self.walk(location)
            self.url=url;self.policy=policy;expected=location;chain=nodes;fd=parent
            try requireCurrent()
        }
        deinit {close(fd)}

        private static func walk(_ location:Location)throws->(Int32,[DatedArchiveHandoff.Node]) {
            var current=open("/",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_NONBLOCK)
            guard current>=0 else {throw Failure.accessUnavailable}
            do {
                var info=stat()
                guard fstat(current,&info)==0,let root=DatedExternalReadback.directoryNode(info)
                else {throw Failure.accessUnavailable}
                var nodes=[root]
                guard !location.forbidden.contains(root) else {throw Failure.notExternalSelection}
                for part in location.canonical.dropFirst().dropLast() {
                    var entry=stat()
                    guard part.withCString({fstatat(current,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                          let before=DatedExternalReadback.directoryNode(entry)
                    else {throw Failure.accessUnavailable}
                    let next=part.withCString{openat(current,$0,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_NONBLOCK)}
                    guard next>=0 else {throw Failure.accessUnavailable}
                    guard fstat(next,&info)==0,DatedExternalReadback.directoryNode(info)==before else {
                        close(next);throw Failure.notRegularOrChanged
                    }
                    close(current);current=next
                    guard !location.forbidden.contains(before) else {throw Failure.notExternalSelection}
                    nodes.append(before)
                }
                if let allowed=location.allowedRoot,!nodes.contains(allowed) {throw Failure.notExternalSelection}
                return (current,nodes)
            } catch {close(current);throw error}
        }

        /// Re-evaluate all canonical path/ancestor and actual app-root
        /// identities at admission and terminal proof. This is a cooperative
        /// coordinated filesystem check, not atomic against malicious
        /// cross-process swap-back of every pathname between observations.
        private func requireCurrent()throws {
            let now=try DatedExternalReadback.location(url,policy:policy)
            guard now==expected else {throw Failure.notRegularOrChanged}
            let (reopened,nodes)=try Self.walk(now)
            defer {close(reopened)}
            var held=stat(),fresh=stat()
            guard nodes==chain,let parent=chain.last,
                  fstat(fd,&held)==0,DatedExternalReadback.directoryNode(held)==parent,
                  fstat(reopened,&fresh)==0,DatedExternalReadback.directoryNode(fresh)==parent
            else {throw Failure.notRegularOrChanged}
        }

        func openRegular()throws->Int32 {
            try requireCurrent()
            let value=expected.name.withCString{openat(fd,$0,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)}
            guard value>=0 else {throw Failure.notRegularOrChanged}
            return value
        }
        func requireBinding(_ fileFD:Int32,stamp:FileStamp)throws {
            func sameEntry()throws {
                var held=stat(),relative=stat(),selected=stat(),canonical=stat()
                guard fstat(fileFD,&held)==0,FileStamp(held)==stamp,
                      expected.name.withCString({fstatat(fd,$0,&relative,AT_SYMLINK_NOFOLLOW)})==0,
                      FileStamp(relative)==stamp,lstat(url.path,&selected)==0,FileStamp(selected)==stamp,
                      lstat(expected.canonicalPath,&canonical)==0,FileStamp(canonical)==stamp
                else {throw Failure.notRegularOrChanged}
            }
            try requireCurrent();try sameEntry()
            try requireCurrent();try sameEntry()
        }
    }

    /// Core actual byte proof on the held original descriptor, inside the
    /// user-authorized coordinated access block in production. The test hook
    /// is always the empty operation outside our disposable native tests.
    private static func readExact(_ url:URL,expected:ExternalBackupTransport.Identity,
        original:DatedArchiveHandoff.Node,token:Token,policy:PathPolicy,beforeTerminal:()->Void)throws->Date {
        try stop(token)
        guard url.isFileURL,url.pathExtension.lowercased()=="zip",expected.isValid,
              let size=UInt64(exactly:expected.bytes),size<=PortableChunkedBackup.maximumPhysicalZIPBytes,
              original.valid else {throw Failure.staleArtifact}
        try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
        let parent=try PinnedParent(url,policy:policy)
        let fd=try parent.openRegular()
        let input=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? input.close()}
        var held=stat(),entry=stat()
        guard fstat(fd,&held)==0,lstat(url.path,&entry)==0,let initial=FileStamp(held),
              FileStamp(entry)==initial else {throw Failure.notRegularOrChanged}
        try parent.requireBinding(fd,stamp:initial)
        guard initial.node != original else {throw Failure.notExternalSelection}
        guard initial.bytes==expected.bytes else {throw Failure.bytesMismatch}
        var digest=SHA256(),count:Int64=0,lastMemory:Int64=0
        while count<expected.bytes {
            try stop(token)
            if count-lastMemory>=16*1024*1024 {
                try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
                lastMemory=count
            }
            let length=Int(min(Int64(bufferBytes),expected.bytes-count))
            let amount=try autoreleasepool{()->Int in
                guard let bytes=try input.read(upToCount:length),!bytes.isEmpty,bytes.count<=length
                else {throw Failure.notRegularOrChanged}
                digest.update(data:bytes);return bytes.count
            }
            count+=Int64(amount)
        }
        try stop(token)
        guard (try input.read(upToCount:1) ?? Data()).isEmpty,count==expected.bytes
        else {throw Failure.notRegularOrChanged}
        let actual=digest.finalize().map{String(format:"%02x",$0)}.joined()
        beforeTerminal()
        try stop(token)
        try parent.requireBinding(fd,stamp:initial)
        guard actual==expected.sha256 else {throw Failure.bytesMismatch}
        let readAt=Date()
        try stop(token)
        return readAt
    }

    #if os(iOS)
    /// Open-in-place from a single explicit Files picker selection. Do not
    /// use the generic restore fallback for app-local paths: a real scope
    /// must be granted. Coordinate the actual URL, never store a bookmark or
    /// infer a provider/destination. Release access immediately after reading.
    static func readSelected(_ selected:URL,expected:Request,token:Token)throws->Date {
        try stop(token)
        guard expected.artifact.valid else {throw Failure.staleArtifact}
        guard selected.isFileURL,selected.pathExtension.lowercased()=="zip" else {throw Failure.notExternalSelection}
        guard selected.startAccessingSecurityScopedResource() else {throw Failure.accessUnavailable}
        defer {selected.stopAccessingSecurityScopedResource()}
        do {
            _=try location(selected,policy:.external)
            var observation:Date?
            try ExternalBackupTransport.coordinatedRead(selected) { actual in
                try stop(token)
                guard observation==nil else {throw Failure.notRegularOrChanged}
                // The actual coordinated URL may legitimately differ from
                // the selected URL. Its own canonical ancestry is pinned.
                observation=try readExact(actual,expected:expected.artifact.identity,
                    original:expected.artifact.archive.node,token:token,policy:.external,beforeTerminal:{})
            }
            // Do not infer the provider location from the coordinator.
            // Prove the original selected parent is still external with its
            // own current no-follow ancestor chain before releasing scope;
            // the provider's actual coordinated URL need not be identical.
            try stop(token)
            _=try PinnedParent(selected,policy:.external)
            try stop(token)
            guard let observation else {throw Failure.accessUnavailable}
            return observation
        } catch let error as Failure {throw error}
        catch is CancellationError {throw CancellationError()}
        catch {throw Failure.accessUnavailable}
    }
    #endif

    #if DEBUG
    /// Byte-reader tests only. No security scope/Files/provider observation
    /// or DatedExternalReadback.Observation is returned by this entry. Tests
    /// use generated private temp files, never an installed user's data.
    static func testReadDisposableZIP(_ url:URL,expected:ExternalBackupTransport.Identity,
        original:DatedArchiveHandoff.Node,token:Token,testRoot:URL?=nil,beforeTerminal:()->Void={})throws {
        _=try readExact(url,expected:expected,original:original,token:token,
            policy:.disposable(root:testRoot ?? url.deletingLastPathComponent()),beforeTerminal:beforeTerminal)
    }
    #endif
}

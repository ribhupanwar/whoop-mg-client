import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Dated private artifact lifecycle, separate from automatic backup
/// freshness and the legacy portable pending job. Durable identity is
/// written only after the actual joint-backend final descriptor proof.
/// Reopening verifies exact original bytes/stamps, never grants deletion,
/// restore, ownership promotion or external-provider success.
enum DatedArchiveHandoff {
    static let receiptKey="strap.backup.datedPrivateArtifact.v1"
    static let pendingName="dated-prior-export-pending-v1"
    private static let archiveName="archive.zip"
    private static let originName="dated-origin.json"
    private static let markerLimit=16*1024
    private static let bufferSize=256*1024

    enum Failure:Error,Equatable {
        case held,changed,unavailable
    }

    struct Node:Codable,Equatable,Sendable {
        let device:UInt64,inode:UInt64
        var valid:Bool {inode != 0}
        init(device:UInt64,inode:UInt64){self.device=device;self.inode=inode}
        fileprivate init(_ value:stat){
            device=UInt64(truncatingIfNeeded:value.st_dev);inode=UInt64(truncatingIfNeeded:value.st_ino)
        }
    }

    struct Stamp:Codable,Equatable,Sendable {
        let node:Node
        let bytes:Int64,modifiedSeconds:Int64,modifiedNanos:Int64,changedSeconds:Int64,changedNanos:Int64
        var valid:Bool {
            node.valid && bytes>0 && (0..<1_000_000_000).contains(modifiedNanos)
                && (0..<1_000_000_000).contains(changedNanos)
        }
        init(node:Node,bytes:Int64,modifiedSeconds:Int64,modifiedNanos:Int64,
             changedSeconds:Int64,changedNanos:Int64){
            self.node=node;self.bytes=bytes;self.modifiedSeconds=modifiedSeconds;self.modifiedNanos=modifiedNanos
            self.changedSeconds=changedSeconds;self.changedNanos=changedNanos
        }
        fileprivate init?(_ value:stat){
            guard (value.st_mode & mode_t(S_IFMT))==mode_t(S_IFREG),value.st_nlink==1,
                  (value.st_mode & mode_t(0o077))==0,
                  let count=Int64(exactly:value.st_size),count>0 else {return nil}
            node=Node(value);bytes=count
            #if canImport(Darwin)
            modifiedSeconds=Int64(value.st_mtimespec.tv_sec);modifiedNanos=Int64(value.st_mtimespec.tv_nsec)
            changedSeconds=Int64(value.st_ctimespec.tv_sec);changedNanos=Int64(value.st_ctimespec.tv_nsec)
            #else
            modifiedSeconds=Int64(value.st_mtim.tv_sec);modifiedNanos=Int64(value.st_mtim.tv_nsec)
            changedSeconds=Int64(value.st_ctim.tv_sec);changedNanos=Int64(value.st_ctim.tv_nsec)
            #endif
        }
    }

    /// Same on-disk private producer marker as the B2b backend. Never
    /// sufficient alone to adopt a pending artifact after a restart.
    struct Origin:Codable,Equatable,Sendable {
        let version:Int
        let operationID:UUID
        let sourceReceipt:DailyLocalBackup.VerifiedReceipt
        let portableSnapshotID:String
        let innerManifestSHA256:String
        let archiveBytes:UInt64
        let archiveSHA256:String
    }

    struct Receipt:Codable,Equatable,Sendable {
        let version:Int
        let origin:Origin
        let support:Node
        let directory:Node
        let archive:Stamp
        let marker:Stamp
        let markerSHA256:String

        var valid:Bool {
            version==1 && origin.version==1 && origin.sourceReceipt.valid
                && origin.portableSnapshotID=="dated-"+origin.operationID.uuidString
                && DatedArchiveHandoff.digestValid(origin.innerManifestSHA256)
                && DatedArchiveHandoff.digestValid(origin.archiveSHA256)
                && DatedArchiveHandoff.digestValid(markerSHA256)
                && support.valid && directory.valid && archive.valid && marker.valid
                && Set([support, directory, archive.node, marker.node].map{
                    "\($0.device):\($0.inode)"
                }).count==4
                && UInt64(exactly:archive.bytes)==origin.archiveBytes
                && origin.archiveBytes<=PortableChunkedBackup.maximumPhysicalZIPBytes
                && marker.bytes<=Int64(DatedArchiveHandoff.markerLimit)
        }
        var date:Date {origin.sourceReceipt.capturedAt}
        var operationID:UUID {origin.operationID}
        var identity:ExternalBackupTransport.Identity {.init(bytes:archive.bytes,sha256:origin.archiveSHA256)}
    }

    enum PendingStatus:Equatable,Sendable {
        case none
        // Informational saved preparation only; not verified/ready to share.
        case recorded(operationID:UUID,date:Date,bytes:Int64)
        case held
    }

    struct FilesRequest:Equatable,Sendable {
        let transport:ExternalBackupTransport.Request
        let artifact:Receipt
    }

    /// Shared by the actual two settings controls. A dated-only operation
    /// never masquerades as a current backup, and restore navigation cannot
    /// race a still-running dated consent/prepare/reverify/Files lifecycle.
    struct RoutePresentation:Equatable {
        let showsCurrentCreating:Bool
        let restoreDisabled:Bool

        init(busy:Bool,recoveryActive:Bool,datedTaskActive:Bool,datedTokenActive:Bool,
             datedFilesActive:Bool,datedConsentActive:Bool) {
            let dated=datedTaskActive || datedTokenActive || datedFilesActive || datedConsentActive
            showsCurrentCreating=busy && !recoveryActive && !dated
            restoreDisabled=recoveryActive || dated
        }
    }

    private static func digestValid(_ s:String)->Bool {
        s.utf8.count==64 && s.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}
    }
    private static func hex<D:Sequence>(_ digest:D)->String where D.Element==UInt8 {
        digest.map{String(format:"%02x",$0)}.joined()
    }
    private static func absent(_ url:URL)->Bool {
        var value=stat()
        return lstat(url.path,&value) != 0 && errno==ENOENT
    }

    static func recorded(_ defaults:UserDefaults)->Receipt? {
        guard let data=defaults.data(forKey:receiptKey),data.count>0,data.count<=markerLimit,
              let receipt=try? JSONDecoder().decode(Receipt.self,from:data),receipt.valid
        else {return nil}
        return receipt
    }

    /// One-shot durable expected identity, only from the actual final
    /// backend observation. Never overwrite even a malformed prior key.
    /// If persistence is interrupted, the existing pending root is held.
    static func record(_ receipt:Receipt,defaults:UserDefaults)throws {
        guard receipt.valid,defaults.object(forKey:receiptKey)==nil else {throw Failure.held}
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let data=try encoder.encode(receipt)
        guard data.count>0,data.count<=markerLimit else {throw Failure.held}
        defaults.set(data,forKey:receiptKey)
        guard defaults.data(forKey:receiptKey)==data else {throw Failure.held}
    }

    /// Cheap metadata-only status. Absence must be actual ENOENT; an
    /// unknown directory, stale/missing/corrupt receipt or interrupted
    /// reservation never receives a create/resume/discard grant.
    static func pendingStatus(support:URL,defaults:UserDefaults = .standard)->PendingStatus {
        guard support.isFileURL else {return .held}
        let pending=support.appendingPathComponent(pendingName,isDirectory:true)
        let reservation=support.appendingPathComponent(pendingName+".partial",isDirectory:true)
        if defaults.object(forKey:receiptKey)==nil {
            return absent(pending) && absent(reservation) ? .none:.held
        }
        guard let receipt=recorded(defaults),absent(reservation) else {return .held}
        var parent=stat(),directory=stat()
        guard lstat(support.path,&parent)==0,(parent.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
              Node(parent)==receipt.support,lstat(pending.path,&directory)==0,
              (directory.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),(directory.st_mode & mode_t(0o077))==0,
              Node(directory)==receipt.directory
        else {return .held}
        return .recorded(operationID:receipt.operationID,date:receipt.date,bytes:receipt.archive.bytes)
    }

    private static func requireAbsent(_ fd:Int32,_ name:String)throws {
        var value=stat()
        guard name.withCString({fstatat(fd,$0,&value,AT_SYMLINK_NOFOLLOW)}) != 0,errno==ENOENT
        else {throw Failure.changed}
    }
    private static func exactChildren(_ fd:Int32)throws {
        let fresh=openat(fd,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        guard fresh>=0 else {throw Failure.unavailable}
        guard let stream=fdopendir(fresh) else {close(fresh);throw Failure.unavailable}
        defer {closedir(stream)}
        var names=Set<Data>()
        let expected:Set<Data>=[Data(archiveName.utf8),Data(originName.utf8)]
        while true {
            errno=0
            guard let entry=readdir(stream) else {
                guard errno==0,names==expected else {throw Failure.changed}
                return
            }
            let name=withUnsafeBytes(of:&entry.pointee.d_name){Data($0.prefix(while:{$0 != 0}))}
            if name==Data(".".utf8) || name==Data("..".utf8) {continue}
            guard expected.contains(name),names.insert(name).inserted else {throw Failure.changed}
        }
    }

    private static func requireProtection(_ url:URL)throws {
        #if os(iOS)
        let fresh=URL(fileURLWithPath:url.path)
        let attributes=try FileManager.default.attributesOfItem(atPath:fresh.path)
        let value=attributes[.protectionKey]
        guard (value as? FileProtectionType)==FileProtectionType.complete
                || (value as? String)==FileProtectionType.complete.rawValue else {throw Failure.unavailable}
        guard try fresh.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup==true
        else {throw Failure.unavailable}
        #else
        throw Failure.unavailable
        #endif
    }

    private static func stop(_ token:ChunkedBackupRepository.ReceiptProofCancellation)throws {
        if token.isCancelled {throw CancellationError()}
    }

    /// Full read-only revalidation on actual held descriptors, even after
    /// process restart. The saved receipt gives exact original stamps and
    /// SHA values, not a path to adopt. No file, marker or preference writes.
    /// Do not use a caller Progress getter during the terminal proof.
    static func reverify(support:URL,expected:Receipt,
                         token:ChunkedBackupRepository.ReceiptProofCancellation)throws->URL {
        guard expected.valid,support.isFileURL else {throw Failure.held}
        try stop(token)
        try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
        let parent=open(support.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        guard parent>=0 else {throw Failure.unavailable}
        defer {close(parent)}
        var parentInfo=stat()
        guard fstat(parent,&parentInfo)==0,(parentInfo.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
              Node(parentInfo)==expected.support else {throw Failure.changed}
        let directory=pendingName.withCString{openat(parent,$0,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)}
        guard directory>=0 else {throw Failure.unavailable}
        defer {close(directory)}
        let pending=support.appendingPathComponent(pendingName,isDirectory:true)
        let zipURL=pending.appendingPathComponent(archiveName)
        let markerURL=pending.appendingPathComponent(originName)
        func openRegular(_ name:String,expectedStamp:Stamp)throws->FileHandle {
            let fd=name.withCString{openat(directory,$0,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)}
            guard fd>=0 else {throw Failure.unavailable}
            var value=stat()
            guard fstat(fd,&value)==0,Stamp(value)==expectedStamp else {close(fd);throw Failure.changed}
            return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        }
        let archive=try openRegular(archiveName,expectedStamp:expected.archive)
        defer {try? archive.close()}
        let marker=try openRegular(originName,expectedStamp:expected.marker)
        defer {try? marker.close()}
        func bindings()throws {
            try stop(token)
            var p=stat(),pPath=stat(),d=stat(),dEntry=stat(),dPath=stat()
            guard fstat(parent,&p)==0,lstat(support.path,&pPath)==0,
                  (p.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),(pPath.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
                  Node(p)==expected.support,Node(pPath)==expected.support,
                  fstat(directory,&d)==0,pendingName.withCString({fstatat(parent,$0,&dEntry,AT_SYMLINK_NOFOLLOW)})==0,
                  lstat(pending.path,&dPath)==0,
                  (d.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),(dEntry.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),
                  (dPath.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),(d.st_mode & mode_t(0o077))==0,
                  Node(d)==expected.directory,Node(dEntry)==expected.directory,Node(dPath)==expected.directory
            else {throw Failure.changed}
            try requireAbsent(parent,pendingName+".partial")
            try exactChildren(directory)
            for (name,url,handle,stamp) in [(archiveName,zipURL,archive,expected.archive),(originName,markerURL,marker,expected.marker)] {
                var held=stat(),entry=stat(),path=stat()
                guard fstat(handle.fileDescriptor,&held)==0,Stamp(held)==stamp,
                      name.withCString({fstatat(directory,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,Stamp(entry)==stamp,
                      lstat(url.path,&path)==0,Stamp(path)==stamp else {throw Failure.changed}
            }
        }
        func protected()throws {
            try bindings()
            for url in [pending,zipURL,markerURL] {try stop(token);try requireProtection(url);try bindings()}
        }
        try protected()
        var metadata=Data()
        while metadata.count<Int(expected.marker.bytes) {
            try stop(token)
            let remaining=Int(expected.marker.bytes)-metadata.count
            guard let bytes=try marker.read(upToCount:remaining),
                  !bytes.isEmpty,bytes.count<=remaining else {throw Failure.changed}
            metadata.append(bytes)
        }
        guard (try marker.read(upToCount:1) ?? Data()).isEmpty,
              hex(SHA256.hash(data:metadata))==expected.markerSHA256,
              try JSONDecoder().decode(Origin.self,from:metadata)==expected.origin
        else {throw Failure.changed}

        var digest=SHA256(),count:Int64=0,lastMemoryCheck:Int64 = -16*1024*1024
        while count<expected.archive.bytes {
            try stop(token)
            if count-lastMemoryCheck>=16*1024*1024 {
                try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
                lastMemoryCheck=count
            }
            let captured=try autoreleasepool{()->Int in
                let limit=Int(min(Int64(bufferSize),expected.archive.bytes-count))
                guard let bytes=try archive.read(upToCount:limit),!bytes.isEmpty,bytes.count<=limit
                else {throw Failure.changed}
                digest.update(data:bytes);return bytes.count
            }
            count+=Int64(captured)
        }
        guard (try archive.read(upToCount:1) ?? Data()).isEmpty,
              count==expected.archive.bytes,hex(digest.finalize())==expected.origin.archiveSHA256
        else {throw Failure.changed}
        // No external callback follows this live descriptor and protection
        // recheck. Future system handoff verifies source again; a picker
        // path cannot establish destination bytes or remote persistence.
        try protected()
        try stop(token)
        return zipURL
    }
}

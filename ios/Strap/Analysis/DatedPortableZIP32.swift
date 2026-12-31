import Foundation
import CryptoKit
import zlib
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Disconnected Phase B2a codec/descriptor proof. No active backup entrypoint,
/// source-receipt admission, protection grant, pathname adoption, publication,
/// cleanup, or restore authority. The next adapter must supply its original
/// already protected exclusive creator FD and pinned private parent, and keep
/// both alive past the complete source/output final proof. Existing portable
/// ZIP and ZIPFoundation callers are untouched.
enum DatedPortableZIP32 {
    private static let chunkSize=ChunkedBackupRepository.chunkSize
    private static let marker=PortableChunkedBackup.marker
    private static let maxMarker=PortableChunkedBackup.maximumManifestBytes
    private static let maxPhysical=PortableChunkedBackup.maximumPhysicalZIPBytes
    private static let maxEntries=PortableChunkedBackup.maximumPhysicalEntries
    private static let reserve=ChunkedBackupRepository.defaultReserveBytes
    private static let pollBytes:UInt64=16*1024*1024
    private static let expectedName="archive.zip.partial"

    enum Failure: Error,Equatable {case invalidPlan,invalidArchive,changedCreator,insufficientSpace}

    struct Cancellation {
        let token:ChunkedBackupRepository.ReceiptProofCancellation
        let progress:Progress?
        init(_ token:ChunkedBackupRepository.ReceiptProofCancellation = .init(),progress:Progress?=nil) {
            self.token=token;self.progress=progress
        }
        // Foundation Progress is overridable; its getter is an arbitrary
        // observation, not terminal proof authority. The integrating owner
        // must bridge UI cancellation into this locked monotonic token.
        func checkTrusted() throws {
            if token.isCancelled {throw CancellationError()}
        }
        func check() throws {
            try checkTrusted()
            if progress?.isCancelled==true {throw CancellationError()}
            try checkTrusted()
        }
    }

    struct Member:Equatable {
        let path:String
        let bytes:UInt64
        let crc32:UInt32
        let sha256:String
    }

    /// Byte-plan values are not authority. Their order is marker first,
    /// followed by unique canonical chunk names in caller's deterministic
    /// order. The existing importer imposes no sorting beyond marker-first.
    struct Plan {
        let snapshot:ChunkedBackupRepository.Snapshot
        fileprivate let members:[Member]
        fileprivate let centralOffset:UInt64
        fileprivate let centralBytes:UInt64
        let physicalBytes:UInt64
        var orderedPaths:[String] {members.map(\.path)}
    }

    private static func digestValid(_ s:String)->Bool {
        s.utf8.count==64 && s.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}
    }
    private static func hex<D:Sequence>(_ digest:D)->String where D.Element==UInt8 {
        digest.map{String(format:"%02x",$0)}.joined()
    }
    private static func chunkPath(_ name:String)->String {
        "chunks/"+String(name.prefix(2))+"/"+name
    }
    private static func canonicalChunk(_ path:String)->Bool {
        let parts=path.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count==3,parts[0]=="chunks",digestValid(String(parts[2])) else {return false}
        return parts[1]==parts[2].prefix(2)
    }

    private static func fingerprint(_ bytes:Data,path:String,cancellation:Cancellation)throws->Member {
        let count=bytes.count
        guard count>0,(path==marker ? count<=maxMarker : canonicalChunk(path) && count>1 && count<=chunkSize+1)
        else {throw Failure.invalidPlan}
        var hash=SHA256(),crc:uLong=0,offset=0
        while offset<count {
            try cancellation.check()
            let n=min(chunkSize,count-offset)
            let lower=bytes.startIndex+offset
            let part=bytes.subdata(in:lower..<(lower+n))
            hash.update(data:part)
            crc=part.withUnsafeBytes{(p:UnsafeRawBufferPointer) in
                zlib.crc32(crc,p.bindMemory(to:UInt8.self).baseAddress,uInt(part.count))
            }
            offset+=n
        }
        try cancellation.check()
        return .init(path:path,bytes:UInt64(count),crc32:UInt32(truncatingIfNeeded:crc),
                     sha256:hex(hash.finalize()))
    }

    static func describeChunk(named name:String,encoded:Data,cancellation:Cancellation)throws->Member {
        guard digestValid(name) else {throw Failure.invalidPlan}
        return try fingerprint(encoded,path:chunkPath(name),cancellation:cancellation)
    }

    private static func sameSnapshot(_ a:ChunkedBackupRepository.Snapshot,
                                     _ b:ChunkedBackupRepository.Snapshot)->Bool {
        a.version==b.version && a.id==b.id && a.createdAt==b.createdAt && a.files==b.files
    }

    /// Bound path normalization and repeated ancestor visits before calling
    /// the existing portable-layout validator. This is metadata only.
    private static func validateMetadataBudget(_ snapshot:ChunkedBackupRepository.Snapshot,
                                               cancellation:Cancellation)throws {
        guard snapshot.files.count<=100_000 else {throw Failure.invalidPlan}
        let maximumBytes=32*1024*1024
        var expanded=0,visits=0,referenceCount=0
        func account(_ path:String)throws {
            try cancellation.check()
            let raw=path.utf8.count,normalized=path.precomposedStringWithCanonicalMapping.lowercased().utf8.count
            guard raw<=maximumBytes-expanded,normalized<=maximumBytes-expanded-raw else {throw Failure.invalidPlan}
            expanded+=raw+normalized
        }
        var ancestors=[String:String]()
        for file in snapshot.files {
            try cancellation.check()
            guard file.path.utf8.count<=4096,file.path.utf8.elementsEqual(file.path.precomposedStringWithCanonicalMapping.utf8),
                  file.chunks.count<=200_000-referenceCount else {throw Failure.invalidPlan}
            referenceCount+=file.chunks.count
            let parts=file.path.split(separator:"/",omittingEmptySubsequences:false)
            guard !parts.isEmpty,parts.count<=128,parts.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}) else {
                throw Failure.invalidPlan
            }
            try account(file.path)
            for n in 1..<parts.count {
                guard visits<200_000 else {throw Failure.invalidPlan}
                visits+=1
                let path=parts.prefix(n).joined(separator:"/")
                try account(path)
                let normalized=path.precomposedStringWithCanonicalMapping.lowercased()
                guard ancestors[normalized]==nil || ancestors[normalized]==path else {throw Failure.invalidPlan}
                ancestors[normalized]=path
            }
        }
    }

    static func makePlan(metadata:Data,chunks:[Member],cancellation:Cancellation)throws->Plan {
        try cancellation.check()
        guard metadata.count>0,metadata.count<=maxMarker,chunks.count<maxEntries else {throw Failure.invalidPlan}
        let snapshot=try JSONDecoder().decode(ChunkedBackupRepository.Snapshot.self,from:metadata)
        try validateMetadataBudget(snapshot,cancellation:cancellation)
        let layout=try PortableChunkedBackup.validateLayout(snapshot)
        guard chunks.count==layout.names.count else {throw Failure.invalidPlan}
        var paths=Set<String>()
        for member in chunks {
            try cancellation.check()
            guard canonicalChunk(member.path),member.bytes>1,member.bytes<=UInt64(chunkSize+1),
                  digestValid(member.sha256),paths.insert(member.path).inserted else {throw Failure.invalidPlan}
        }
        guard paths==Set(layout.names.map(chunkPath)) else {throw Failure.invalidPlan}
        let members=[try fingerprint(metadata,path:marker,cancellation:cancellation)]+chunks
        // Exact ordinary stored ZIP size, including every checked name and
        // local/central header plus the only 22-byte end record.
        var local:UInt64=0,central:UInt64=0
        for member in members {
            try cancellation.check()
            let nameBytes=UInt64(member.path.utf8.count)
            guard nameBytes>0,nameBytes<=128,
                  30+nameBytes<=maxPhysical-local,member.bytes<=maxPhysical-local-30-nameBytes,
                  46+nameBytes<=maxPhysical-central else {throw Failure.invalidPlan}
            local+=30+nameBytes+member.bytes;central+=46+nameBytes
        }
        guard members.count>0,members.count<=maxEntries,central<=maxPhysical-local,
              22<=maxPhysical-local-central else {throw Failure.invalidPlan}
        return .init(snapshot:snapshot,members:members,centralOffset:local,centralBytes:central,
                     physicalBytes:local+central+22)
    }

    struct Node:Equatable,Sendable {
        let device:UInt64,inode:UInt64
        fileprivate init(_ s:stat) {
            device=UInt64(truncatingIfNeeded:s.st_dev);inode=UInt64(truncatingIfNeeded:s.st_ino)
        }
    }

    struct Stamp:Equatable,Sendable {
        let node:Node
        let bytes:UInt64,modifiedSeconds:Int64,modifiedNanos:Int64,changedSeconds:Int64,changedNanos:Int64
        fileprivate init?(_ s:stat) {
            guard (s.st_mode & mode_t(S_IFMT))==mode_t(S_IFREG),s.st_nlink==1,
                  let n=UInt64(exactly:s.st_size) else {return nil}
            node=Node(s);bytes=n
            #if canImport(Darwin)
            modifiedSeconds=Int64(s.st_mtimespec.tv_sec);modifiedNanos=Int64(s.st_mtimespec.tv_nsec)
            changedSeconds=Int64(s.st_ctimespec.tv_sec);changedNanos=Int64(s.st_ctimespec.tv_nsec)
            #else
            modifiedSeconds=Int64(s.st_mtim.tv_sec);modifiedNanos=Int64(s.st_mtim.tv_nsec)
            changedSeconds=Int64(s.st_ctim.tv_sec);changedNanos=Int64(s.st_ctim.tv_nsec)
            #endif
        }
    }

    /// Called at the ORIGINAL creator descriptor by the owner, immediately
    /// after exclusive creation/protection and before any arbitrary callback.
    /// A later path observation must never be substituted for this value.
    static func creatorStamp(_ creator:FileHandle)throws->Stamp {
        let stamp=try observeHeldStamp(creator)
        guard stamp.bytes==0 else {throw Failure.changedCreator}
        return stamp
    }

    /// Observation of the SAME held descriptor only, not acquisition of
    /// ownership. The private owner must compare to its exact known stamp
    /// or its admitted exclusive-rename transition.
    static func observeHeldStamp(_ creator:FileHandle)throws->Stamp {
        var s=stat()
        guard fstat(creator.fileDescriptor,&s)==0,let stamp=Stamp(s) else {
            throw Failure.changedCreator
        }
        return stamp
    }

    struct Proof:Equatable,Sendable {
        let archiveBytes:UInt64
        let sha256:String
        let originalFinalStamp:Stamp
    }

    /// The adapter never opens a replacement output pathname. Its one
    /// original O_RDWR descriptor remains live; relative no-follow stat of
    /// the private parent entry must match the full original stamp. The
    /// caller's separate protection/ancestor proof still belongs to B2b.
    private final class Descriptor {
        let parentFD:Int32
        let parentNode:Node
        let creator:FileHandle
        let entryName:String
        private(set) var stamp:Stamp

        init(parentFD:Int32,creator:FileHandle,expected:Stamp,entryName:String=DatedPortableZIP32.expectedName,
             requiresEmpty:Bool=true)throws {
            var parent=stat()
            let flags=fcntl(creator.fileDescriptor,F_GETFL)
            guard (!requiresEmpty || expected.bytes==0),
                  (entryName==DatedPortableZIP32.expectedName || (!requiresEmpty && entryName=="archive.zip")),
                  flags>=0,(flags & O_ACCMODE)==O_RDWR,(flags & O_APPEND)==0,
                  fstat(parentFD,&parent)==0,(parent.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR)
            else {throw Failure.changedCreator}
            self.parentFD=parentFD;parentNode=Node(parent);self.creator=creator;self.entryName=entryName;stamp=expected
            try requireCurrent()
        }

        private func current()throws->Stamp {
            var parent=stat(),held=stat(),entry=stat()
            guard fstat(parentFD,&parent)==0,(parent.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),Node(parent)==parentNode,
                  fstat(creator.fileDescriptor,&held)==0,let actual=Stamp(held),
                  entryName.withCString({fstatat(parentFD,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                  Stamp(entry)==actual else {throw Failure.changedCreator}
            return actual
        }

        func requireCurrent()throws {
            guard try current()==stamp else {throw Failure.changedCreator}
        }

        func append(_ data:Data)throws {
            try requireCurrent()
            guard let count=UInt64(exactly:data.count),count<=DatedPortableZIP32.maxPhysical-stamp.bytes else {throw Failure.invalidPlan}
            let old=stamp
            // No arbitrary callback between original stamp, own synchronous
            // append and new stamp. A throwing write is never re-enrolled.
            try creator.seek(toOffset:old.bytes)
            try creator.write(contentsOf:data)
            let after=try current()
            guard after.node==old.node,after.bytes==old.bytes+count else {throw Failure.changedCreator}
            stamp=after
        }

        func seal()throws {
            try requireCurrent()
            try creator.synchronize()
            try requireCurrent()
        }

        func read(_ offset:UInt64,_ count:Int,cancellation:Cancellation,terminal:Bool=false)throws->Data {
            if terminal {try cancellation.checkTrusted()} else {try cancellation.check()}
            try requireCurrent()
            guard count>=0,count<=DatedPortableZIP32.maxMarker,offset<=stamp.bytes,
                  UInt64(count)<=stamp.bytes-offset else {throw Failure.invalidArchive}
            try creator.seek(toOffset:offset)
            var data=Data()
            data.reserveCapacity(count)
            while data.count<count {
                if terminal {try cancellation.checkTrusted()} else {try cancellation.check()}
                try requireCurrent()
                let n=min(DatedPortableZIP32.chunkSize,count-data.count)
                guard let part=try creator.read(upToCount:n),!part.isEmpty,part.count<=n else {throw Failure.invalidArchive}
                data.append(part)
            }
            try requireCurrent()
            return data
        }
    }

    private static func add16(_ x:UInt16,to data:inout Data) {
        data.append(UInt8(truncatingIfNeeded:x));data.append(UInt8(truncatingIfNeeded:x>>8))
    }
    private static func add32(_ x:UInt32,to data:inout Data) {
        add16(UInt16(truncatingIfNeeded:x),to:&data);add16(UInt16(truncatingIfNeeded:x>>16),to:&data)
    }
    private static func localHeader(_ member:Member)->Data {
        var d=Data()
        add32(0x04034b50,to:&d);add16(20,to:&d);add16(0x0800,to:&d);add16(0,to:&d)
        add16(0,to:&d);add16(0x0021,to:&d)
        add32(member.crc32,to:&d);add32(UInt32(member.bytes),to:&d);add32(UInt32(member.bytes),to:&d)
        add16(UInt16(member.path.utf8.count),to:&d);add16(0,to:&d);d.append(contentsOf:member.path.utf8)
        return d
    }
    private static func centralHeader(_ member:Member,offset:UInt32)->Data {
        var d=Data()
        add32(0x02014b50,to:&d);add16(0x0314,to:&d);add16(20,to:&d);add16(0x0800,to:&d);add16(0,to:&d)
        add16(0,to:&d);add16(0x0021,to:&d)
        add32(member.crc32,to:&d);add32(UInt32(member.bytes),to:&d);add32(UInt32(member.bytes),to:&d)
        add16(UInt16(member.path.utf8.count),to:&d);add16(0,to:&d);add16(0,to:&d);add16(0,to:&d);add16(0,to:&d)
        add32(UInt32(0o100600)<<16,to:&d);add32(offset,to:&d);d.append(contentsOf:member.path.utf8)
        return d
    }
    private static func endRecord(_ plan:Plan)->Data {
        var d=Data()
        add32(0x06054b50,to:&d);add16(0,to:&d);add16(0,to:&d)
        let count=UInt16(plan.members.count)
        add16(count,to:&d);add16(count,to:&d)
        add32(UInt32(plan.centralBytes),to:&d);add32(UInt32(plan.centralOffset),to:&d);add16(0,to:&d)
        return d
    }

    typealias NextMember=()throws->String?
    typealias AppendMember=(String,Data)throws->Void
    typealias CompareMember=(String,Data)throws->Void

    /// The one original descriptor writer. Sequential source producers may
    /// retain neither this object nor its authority: weak, creator-thread
    /// closures are revoked before the terminal package proof.
    private final class SequentialSession {
        let plan:Plan
        let output:Descriptor
        let cancellation:Cancellation
        let availableBytes:()->Int64?
        let checkMemory:Bool
        let willWrite:(Stamp)throws->Void
        let didWrite:(Stamp,Stamp)throws->Void
        private let owner=pthread_self()
        private var lastCapacity:UInt64=0,entriesSinceCapacity=0
        private var hash=SHA256(),offsets=[UInt32](),index=0
        private var written=[String:Location]()
        private var active=true,busy=false,failed=false,admitted=false

        init(_ plan:Plan,parentFD:Int32,creator:FileHandle,expectedCreator:Stamp,
             cancellation:Cancellation,availableBytes:@escaping ()->Int64?,checkMemory:Bool,
             willWrite:@escaping (Stamp)throws->Void,didWrite:@escaping (Stamp,Stamp)throws->Void)throws {
            self.plan=plan;self.cancellation=cancellation
            self.availableBytes=availableBytes;self.checkMemory=checkMemory
            self.willWrite=willWrite;self.didWrite=didWrite
            output=try Descriptor(parentFD:parentFD,creator:creator,expected:expectedCreator)
            offsets.reserveCapacity(plan.members.count)
        }
        private func requireOwner()throws {
            guard pthread_equal(owner,pthread_self()) != 0 else {throw Failure.changedCreator}
        }
        private func requireActive()throws {
            try requireOwner()
            guard active,!busy,!failed else {failed=true;throw Failure.changedCreator}
        }
        private func requireNotFailed()throws {
            if failed {throw Failure.changedCreator}
        }
        func revoke() {active=false}

        func capacity()throws {
            try cancellation.check()
            if checkMemory {try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())}
            let free=availableBytes()
            try cancellation.check()
            if checkMemory {try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())}
            // Progress, capacity and transition observers are external to
            // this codec; each is followed by actual original FD checks.
            try output.requireCurrent()
            try requireNotFailed()
            guard output.stamp.bytes<=plan.physicalBytes else {throw Failure.invalidArchive}
            let remaining=plan.physicalBytes-output.stamp.bytes
            guard let free,free>=DatedPortableZIP32.reserve,remaining<=UInt64(free-DatedPortableZIP32.reserve)
            else {throw Failure.insufficientSpace}
            lastCapacity=output.stamp.bytes;entriesSinceCapacity=0
        }

        private func emit(_ data:Data)throws {
            var offset=0
            while offset<data.count {
                try cancellation.check()
                if output.stamp.bytes-lastCapacity>=DatedPortableZIP32.pollBytes {try capacity()}
                try requireNotFailed()
                let n=min(DatedPortableZIP32.chunkSize,data.count-offset)
                let lower=data.startIndex+offset
                let part=data.subdata(in:lower..<(lower+n))
                let before=output.stamp
                // Actual protected owner rechecks its exact original
                // binding and native protection before any plaintext write.
                try willWrite(before)
                try output.requireCurrent()
                try requireNotFailed()
                try cancellation.checkTrusted()
                try output.append(part)
                // Only the exact original synchronous own-write transition
                // may advance the reservation owner's cleanup stamp. The
                // observer cannot authorize a different node or stale stamp;
                // we independently check the actual original binding again.
                try didWrite(before,output.stamp)
                try output.requireCurrent()
                try requireNotFailed()
                hash.update(data:part);offset+=n
            }
        }

        func next()throws->String? {
            try requireActive()
            guard !admitted else {failed=true;throw Failure.invalidPlan}
            if index==plan.members.count {return nil}
            busy=true;defer {busy=false}
            do {
                try cancellation.check()
                if entriesSinceCapacity>=64 {try capacity()}
                try output.requireCurrent()
                try requireNotFailed()
                entriesSinceCapacity+=1
                admitted=true
                return plan.members[index].path
            } catch {failed=true;throw error}
        }

        func append(_ path:String,_ body:Data)throws {
            try requireActive()
            guard admitted,index<plan.members.count else {failed=true;throw Failure.invalidPlan}
            busy=true;defer {busy=false}
            do {
                let member=plan.members[index]
                try cancellation.check()
                try output.requireCurrent()
                guard path==member.path,UInt64(body.count)==member.bytes,
                      try DatedPortableZIP32.fingerprint(body,path:member.path,cancellation:cancellation)==member
                else {throw Failure.invalidPlan}
                try requireNotFailed()
                offsets.append(UInt32(output.stamp.bytes))
                try emit(DatedPortableZIP32.localHeader(member))
                let location=Location(offset:output.stamp.bytes,bytes:body.count)
                try emit(body)
                guard written.updateValue(location,forKey:path)==nil else {throw Failure.invalidPlan}
                index+=1;admitted=false
            } catch {failed=true;throw error}
        }

        // Literal encoded-byte equality for repeated logical chunks against
        // the original already written archive. No hash-only dedupe or
        // extra on-disk chunk repository is needed in the second pass.
        func compare(_ path:String,_ body:Data)throws {
            try requireActive()
            guard !admitted,DatedPortableZIP32.canonicalChunk(path),
                  let location=written[path],location.bytes==body.count else {failed=true;throw Failure.invalidPlan}
            busy=true;defer {busy=false}
            do {
                let actual=try output.read(location.offset,location.bytes,cancellation:cancellation)
                guard actual==body else {throw Failure.invalidArchive}
                try requireNotFailed()
            } catch {failed=true;throw error}
        }

        func finish()throws->Proof {
            try requireActive()
            guard !admitted,index==plan.members.count else {failed=true;throw Failure.invalidPlan}
            // No retained producer closure can append after this boundary.
            active=false;busy=true;defer {busy=false}
            try output.requireCurrent()
            guard output.stamp.bytes==plan.centralOffset else {throw Failure.invalidArchive}
            for (member,offset) in zip(plan.members,offsets) {
                try cancellation.check()
                if entriesSinceCapacity>=64 {try capacity()}
                entriesSinceCapacity+=1
                try emit(DatedPortableZIP32.centralHeader(member,offset:offset))
            }
            try emit(DatedPortableZIP32.endRecord(plan))
            guard output.stamp.bytes==plan.physicalBytes else {throw Failure.invalidArchive}
            try output.seal()
            let finalStamp=output.stamp,writtenDigest=DatedPortableZIP32.hex(hash.finalize())
            try capacity()
            try DatedPortableZIP32.verifyArchive(plan,physicalBytes:finalStamp.bytes,cancellation:cancellation,
                checkMemory:checkMemory,readAt:{try self.output.read($0,$1,cancellation:self.cancellation)})
            // The last arbitrary observations precede the independent final
            // whole-FD digest and live stamp; locked token only afterward.
            try capacity()
            try requireNotFailed()
            guard output.stamp==finalStamp else {throw Failure.changedCreator}
            let sha=try DatedPortableZIP32.wholeDigest(output,stamp:finalStamp,cancellation:cancellation)
            guard sha==writtenDigest else {throw Failure.changedCreator}
            return .init(archiveBytes:finalStamp.bytes,sha256:sha,originalFinalStamp:finalStamp)
        }
    }

    /// Prior member-request API remains a wrapper around the same writer,
    /// preserving capacity-before-supplier and exact verification behavior.
    static func buildAndVerify(_ plan:Plan,parentFD:Int32,creator:FileHandle,expectedCreator:Stamp,
        cancellation:Cancellation,availableBytes:@escaping ()->Int64?,
        memberBody:(String)throws->Data)throws->Proof {
        try buildAndVerifySequential(plan,parentFD:parentFD,creator:creator,expectedCreator:expectedCreator,
            cancellation:cancellation,availableBytes:availableBytes,willWrite:{_ in},didWrite:{_,_ in},
            produce:{next,append,_ in
                while let path=try next() {try append(path,try memberBody(path))}
            })
    }

    /// Real sequential two-pass caller never rereads an entire source file
    /// for each unique chunk. Each next/append is one bounded exact member;
    /// the private source producer owns the order and full-file verification.
    static func buildAndVerifySequential(_ plan:Plan,parentFD:Int32,creator:FileHandle,expectedCreator:Stamp,
        cancellation:Cancellation,availableBytes:@escaping ()->Int64?,checkMemory:Bool=false,
        willWrite:@escaping (Stamp)throws->Void,didWrite:@escaping (Stamp,Stamp)throws->Void,
        produce:(NextMember,AppendMember,CompareMember)throws->Void)throws->Proof {
        try buildAndVerifySequentialSession(plan,parentFD:parentFD,creator:creator,expectedCreator:expectedCreator,
            cancellation:cancellation,availableBytes:availableBytes,checkMemory:checkMemory,
            willWrite:willWrite,didWrite:didWrite,produce:{next,append,compare in
                try produce(next,append,compare)
            })
    }

    #if DEBUG
    /// The same private writer, with deliberately retainable weak callbacks
    /// only for synthetic revocation and reentrancy tests. The ordinary
    /// synchronous producer still cannot retain its callbacks in source.
    static func testBuildAndVerifySequential(_ plan:Plan,parentFD:Int32,creator:FileHandle,expectedCreator:Stamp,
        cancellation:Cancellation,availableBytes:@escaping ()->Int64?,checkMemory:Bool=false,
        willWrite:@escaping (Stamp)throws->Void,didWrite:@escaping (Stamp,Stamp)throws->Void,
        produce:(@escaping NextMember,@escaping AppendMember,@escaping CompareMember)throws->Void)throws->Proof {
        try buildAndVerifySequentialSession(plan,parentFD:parentFD,creator:creator,expectedCreator:expectedCreator,
            cancellation:cancellation,availableBytes:availableBytes,checkMemory:checkMemory,
            willWrite:willWrite,didWrite:didWrite,produce:produce)
    }
    #endif

    private static func buildAndVerifySequentialSession(_ plan:Plan,parentFD:Int32,creator:FileHandle,expectedCreator:Stamp,
        cancellation:Cancellation,availableBytes:@escaping ()->Int64?,checkMemory:Bool,
        willWrite:@escaping (Stamp)throws->Void,didWrite:@escaping (Stamp,Stamp)throws->Void,
        produce:(@escaping NextMember,@escaping AppendMember,@escaping CompareMember)throws->Void)throws->Proof {
        let session=try SequentialSession(plan,parentFD:parentFD,creator:creator,expectedCreator:expectedCreator,
            cancellation:cancellation,availableBytes:availableBytes,checkMemory:checkMemory,willWrite:willWrite,didWrite:didWrite)
        defer {session.revoke()}
        try session.capacity()
        try produce({[weak session] in
            guard let session else {throw Failure.changedCreator}
            return try session.next()
        },{[weak session] path,body in
            guard let session else {throw Failure.changedCreator}
            try session.append(path,body)
        },{[weak session] path,body in
            guard let session else {throw Failure.changedCreator}
            try session.compare(path,body)
        })
        return try session.finish()
    }

    private static func wholeDigest(_ output:Descriptor,stamp:Stamp,cancellation:Cancellation)throws->String {
        var actualHash=SHA256(),offset:UInt64=0
        while offset<stamp.bytes {
            try autoreleasepool {
                try cancellation.checkTrusted()
                let n=Int(min(UInt64(chunkSize),stamp.bytes-offset))
                let data=try output.read(offset,n,cancellation:cancellation,terminal:true)
                actualHash.update(data:data);offset+=UInt64(n)
            }
        }
        let sha=hex(actualHash.finalize())
        try cancellation.checkTrusted()
        try output.requireCurrent()
        try cancellation.checkTrusted()
        guard output.stamp==stamp else {throw Failure.changedCreator}
        return sha
    }

    /// Post-source-cleanup and post-exclusive-rename verification on the
    /// SAME retained O_RDWR creator FD. expectedStamp is supplied only by
    /// the owner from its admitted original-descriptor rename observation.
    /// Never reopen or adopt a final output path; no arbitrary callbacks.
    static func reverifyHeld(_ proof:Proof,parentFD:Int32,creator:FileHandle,entryName:String,
                             expectedStamp:Stamp,token:ChunkedBackupRepository.ReceiptProofCancellation)throws {
        let before=proof.originalFinalStamp
        guard expectedStamp.node==before.node,expectedStamp.bytes==proof.archiveBytes,
              expectedStamp.modifiedSeconds==before.modifiedSeconds,expectedStamp.modifiedNanos==before.modifiedNanos
        else {throw Failure.changedCreator}
        let output=try Descriptor(parentFD:parentFD,creator:creator,expected:expectedStamp,
            entryName:entryName,requiresEmpty:false)
        guard try wholeDigest(output,stamp:expectedStamp,cancellation:.init(token))==proof.sha256
        else {throw Failure.changedCreator}
    }

    private struct Location {let offset:UInt64,bytes:Int}

    /// Independent strict canonical parser/decoded readback for this writer.
    /// It does not grant descriptor ownership, and is also usable with small
    /// synthetic in-memory malformed ZIP controls. Never extracts a path.
    static func verifyArchive(_ plan:Plan,physicalBytes:UInt64,cancellation:Cancellation,
                              checkMemory:Bool=false,readAt:(UInt64,Int)throws->Data)throws {
        func requireMemory()throws {
            if checkMemory {try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())}
        }
        try cancellation.check();try requireMemory()
        guard physicalBytes==plan.physicalBytes,physicalBytes>=22,physicalBytes<=maxPhysical
        else {throw Failure.invalidArchive}
        func read(_ offset:UInt64,_ length:Int)throws->Data {
            try cancellation.check()
            guard length>=0,length<=maxMarker,offset<=physicalBytes,
                  UInt64(length)<=physicalBytes-offset else {throw Failure.invalidArchive}
            let data=try readAt(offset,length)
            guard data.count==length else {throw Failure.invalidArchive}
            return data
        }
        func u16(_ d:Data,_ i:Int)->UInt16 {
            let j=d.startIndex+i
            return UInt16(d[j]) | (UInt16(d[j+1])<<8)
        }
        func u32(_ d:Data,_ i:Int)->UInt32 {
            UInt32(u16(d,i)) | (UInt32(u16(d,i+2))<<16)
        }
        let trailer=physicalBytes-22,e=try read(trailer,22)
        let count=Int(u16(e,10)),centralSize=UInt64(u32(e,12)),centralStart=UInt64(u32(e,16))
        guard u32(e,0)==0x06054b50,u16(e,4)==0,u16(e,6)==0,Int(u16(e,8))==count,
              count>0,count<=maxEntries,count==plan.members.count,u16(e,20)==0,
              centralStart<=trailer,centralSize==trailer-centralStart,
              centralStart==plan.centralOffset,centralSize==plan.centralBytes
        else {throw Failure.invalidArchive}
        var central=centralStart,local:UInt64=0,locations=[String:Location]()
        for (index,expected) in plan.members.enumerated() {
            try autoreleasepool {
                try cancellation.check()
                if index%64==0 {try requireMemory()}
                guard central<=trailer,46<=trailer-central else {throw Failure.invalidArchive}
                let c=try read(central,46)
                let n=Int(u16(c,28)),bytes=UInt64(u32(c,24)),crc=u32(c,16)
                guard u32(c,0)==0x02014b50,u16(c,4)==0x0314,u16(c,6)==20,u16(c,8)==0x0800,
                      u16(c,10)==0,u16(c,12)==0,u16(c,14)==0x0021,
                      u32(c,20)==u32(c,24),bytes==expected.bytes,crc==expected.crc32,
                      n>0,n<=128,UInt64(n)<=trailer-central-46,
                      u16(c,30)==0,u16(c,32)==0,u16(c,34)==0,u16(c,36)==0,
                      u32(c,38)==(UInt32(0o100600)<<16),UInt64(u32(c,42))==local
                else {throw Failure.invalidArchive}
                let nameBytes=try read(central+46,n)
                guard let path=String(data:nameBytes,encoding:.utf8),Data(path.utf8)==nameBytes,
                      path==expected.path,locations[path]==nil,
                      (index==0 ? path==marker : canonicalChunk(path)),
                      local<=centralStart,30+UInt64(n)<=centralStart-local,
                      bytes<=centralStart-local-30-UInt64(n)
                else {throw Failure.invalidArchive}
                let l=try read(local,30)
                guard u32(l,0)==0x04034b50,u16(l,4)==20,u16(l,6)==0x0800,u16(l,8)==0,
                      u16(l,10)==0,u16(l,12)==0x0021,u32(l,14)==crc,
                      UInt64(u32(l,18))==bytes,UInt64(u32(l,22))==bytes,
                      Int(u16(l,26))==n,u16(l,28)==0,
                      try read(local+30,n)==nameBytes else {throw Failure.invalidArchive}
                let dataOffset=local+30+UInt64(n)
                let body=try read(dataOffset,Int(bytes))
                guard try fingerprint(body,path:path,cancellation:cancellation)==expected else {throw Failure.invalidArchive}
                if index==0 {
                    try requireMemory()
                    let actual=try JSONDecoder().decode(ChunkedBackupRepository.Snapshot.self,from:body)
                    guard sameSnapshot(actual,plan.snapshot) else {throw Failure.invalidArchive}
                    try requireMemory()
                }
                locations[path] = .init(offset:dataOffset,bytes:Int(bytes))
                local=dataOffset+bytes;central+=46+UInt64(n)
            }
        }
        guard local==centralStart,central==trailer,locations.count==count else {throw Failure.invalidArchive}
        // Every decoded logical byte is verified from these actual stored
        // chunk records, including repeated chunk references and empty files.
        // The existing version-1 storage decoder is the only codec authority.
        var logicalWork=0
        for (fileIndex,file) in plan.snapshot.files.enumerated() {
            try cancellation.check()
            if fileIndex%64==0 {try requireMemory()}
            var whole=SHA256(),remaining=file.bytes
            for name in file.chunks {
                try autoreleasepool {
                    try cancellation.check()
                    logicalWork+=1
                    if logicalWork%64==0 {try requireMemory()}
                    guard remaining>0,let loc=locations[chunkPath(name)] else {throw Failure.invalidArchive}
                    let expectedBytes=Int(min(Int64(chunkSize),remaining))
                    let record=try read(loc.offset,loc.bytes)
                    let decoded=try ChunkedBackupRepository.decodeDatedPortableRecord(record,named:name,expectedBytes:expectedBytes)
                    remaining-=Int64(decoded.count);whole.update(data:decoded)
                }
            }
            guard remaining==0,hex(whole.finalize())==file.sha256 else {throw Failure.invalidArchive}
        }
        try cancellation.check();try requireMemory()
    }
}

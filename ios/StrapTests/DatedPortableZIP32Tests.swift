import Foundation
import CryptoKit
import Darwin
import XCTest
import ZIPFoundation
@testable import Strap

/// Phase B2a only. Real disposable creator descriptors and synthetic contents.
/// No actual source lease integration, user files, final publication, provider
/// handoff, app restore, or filesystem-protection claim in these tests.
final class DatedPortableZIP32Tests:XCTestCase {
    typealias Codec=DatedPortableZIP32
    private struct Fixture {
        let metadata:Data
        let snapshot:ChunkedBackupRepository.Snapshot
        let plan:Codec.Plan
        let chunks:[Codec.Member]
        let bodies:[String:Data]
    }
    private enum FixtureError:Error {case missing}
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
    private func hash(_ data:Data)->String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private func path(_ hash:String)->String {
        "chunks/"+String(hash.prefix(2))+"/"+hash
    }
    private func fixture(wrongLogicalChunk:Bool=false,wrongFileHash:Bool=false,extraFiles:Int=0)throws->Fixture {
        var logical:[(String,Data)]=[
            ("manifest.json",Data("synthetic metadata".utf8)),
            ("persisted-records.plist",Data("synthetic preferences".utf8)),
            ("history.sqlite",Data(repeating:0x42,count:ChunkedBackupRepository.chunkSize*2)),
            ("sleep-recovery/empty.json",Data())
        ]
        for i in 0..<extraFiles {
            logical.append(("sleep-recovery/extra-\(i).json",Data("synthetic-\(i)".utf8)))
        }
        let cancel=Codec.Cancellation()
        var members=[Codec.Member](),bodies=[String:Data](),entries=[ChunkedBackupRepository.FileEntry]()
        for (name,data) in logical {
            var offset=0,names=[String]()
            while offset<data.count {
                let n=min(ChunkedBackupRepository.chunkSize,data.count-offset)
                let chunk=data.subdata(in:offset..<(offset+n))
                let digest=hash(chunk)
                names.append(digest)
                if bodies[path(digest)]==nil {
                    let wrong=wrongLogicalChunk && name=="history.sqlite"
                    let record=try ChunkedBackupRepository.encodeDatedPortableRecord(wrong
                        ? Data(repeating:0x43,count:chunk.count):chunk)
                    bodies[path(digest)]=record
                    members.append(try Codec.describeChunk(named:digest,encoded:record,cancellation:cancel))
                }
                offset+=n
            }
            entries.append(.init(path:name,bytes:Int64(data.count),
                sha256:wrongFileHash && name=="history.sqlite" ? String(repeating:"0",count:64):hash(data),chunks:names))
        }
        let snapshot=ChunkedBackupRepository.Snapshot(version:1,id:"dated-proof",createdAt:Date(timeIntervalSince1970:100),files:entries)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let metadata=try encoder.encode(snapshot)
        bodies[PortableChunkedBackup.marker]=metadata
        // Portable importer requires marker first, not sorted chunk order.
        members=members.sorted{$0.path>$1.path}
        let plan=try Codec.makePlan(metadata:metadata,chunks:members,cancellation:cancel)
        return .init(metadata:metadata,snapshot:snapshot,plan:plan,chunks:members,bodies:bodies)
    }

    private func root()throws->URL {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("dated-zip32-tests-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        return url
    }

    // Each test owns only this new disposable, exclusive private directory.
    // No path is adopted on a preexisting file; the original O_RDWR FD stays
    // open. Physical Complete data protection is a separate B2b/iPhone gate.
    private func withOutput<T>(_ root:URL,_ body:(URL,Int32,FileHandle,Codec.Stamp)throws->T)throws->T {
        let parent=root.appendingPathComponent("exclusive-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:false)
        let parentFD=open(parent.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        guard parentFD>=0 else {throw FixtureError.missing}
        defer {close(parentFD)}
        let name="archive.zip.partial"
        let fd=name.withCString{openat(parentFD,$0,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW,mode_t(0o600))}
        guard fd>=0 else {throw FixtureError.missing}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? handle.close()}
        let expected=try Codec.creatorStamp(handle)
        return try body(parent.appendingPathComponent(name),parentFD,handle,expected)
    }

    private func body(_ fixture:Fixture,_ name:String)throws->Data {
        guard let data=fixture.bodies[name] else {throw FixtureError.missing}
        return data
    }
    private func build(_ fixture:Fixture,root:URL)throws->(Codec.Proof,Data) {
        try withOutput(root){url,parent,handle,stamp in
            let proof=try Codec.buildAndVerify(fixture.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(),availableBytes:{Int64.max},memberBody:{try self.body(fixture,$0)})
            let bytes=try Data(contentsOf:url)
            XCTAssertEqual(proof.archiveBytes,UInt64(bytes.count))
            XCTAssertEqual(proof.sha256,hash(bytes))
            XCTAssertEqual(proof.originalFinalStamp.node,stamp.node)
            XCTAssertEqual(proof.originalFinalStamp.bytes,proof.archiveBytes)
            return (proof,bytes)
        }
    }

    func testKnownCRCAndExistingRawAndCompressedRecordCodec()throws {
        let bytes=Data("123456789".utf8)
        let known=try Codec.describeChunk(named:String(repeating:"a",count:64),encoded:bytes,cancellation:.init())
        XCTAssertEqual(known.crc32,0xcbf43926)
        for data in [Data([19,21,102,4,8,97,25,84]),Data(repeating:0x42,count:ChunkedBackupRepository.chunkSize)] {
            let encoded=try ChunkedBackupRepository.encodeDatedPortableRecord(data)
            XCTAssertEqual(encoded.first,data.count<100 ? UInt8(0):UInt8(1))
            XCTAssertEqual(try ChunkedBackupRepository.decodeDatedPortableRecord(encoded,named:hash(data),expectedBytes:data.count),data)
            XCTAssertThrowsError(try ChunkedBackupRepository.decodeDatedPortableRecord(encoded,named:hash(data),expectedBytes:data.count-1))
        }
    }

    func testDeterministicHeldDescriptorRoundtripAndRepeatedLogicalChunks()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        XCTAssertEqual(f.snapshot.files.first(where:{$0.path=="history.sqlite"})?.chunks.count,2)
        XCTAssertEqual(Set(try XCTUnwrap(f.snapshot.files.first(where:{$0.path=="history.sqlite"})).chunks).count,1)
        XCTAssertTrue(f.snapshot.files.contains(where:{$0.bytes==0 && $0.chunks.isEmpty}))
        let a=try build(f,root:root),b=try build(f,root:root)
        XCTAssertEqual(a.0.archiveBytes,b.0.archiveBytes)
        XCTAssertEqual(a.0.sha256,b.0.sha256)
        XCTAssertEqual(a.1,b.1)
        XCTAssertNotEqual(a.0.originalFinalStamp.node,b.0.originalFinalStamp.node)
    }

    private func verify(_ f:Fixture,_ data:Data,cancellation:Codec.Cancellation = .init())throws {
        try Codec.verifyArchive(f.plan,physicalBytes:UInt64(data.count),cancellation:cancellation,readAt:{offset,n in
            let start=Int(offset)
            guard start<=data.count,n<=data.count-start else {throw FixtureError.missing}
            return data.subdata(in:start..<(start+n))
        })
    }
    private func u16(_ d:Data,_ i:Int)->Int {Int(d[i]) | (Int(d[i+1])<<8)}
    private func u32(_ d:Data,_ i:Int)->Int {u16(d,i) | (u16(d,i+2)<<16)}

    /// Exercise both stored-member and later repeated logical-chunk reads
    /// with the existing verifier, using only a bounded synthetic archive.
    /// The exact read trace selects the same body at each proof stage.
    func testPooledReadbackPreservesExactBytesAndRejectsShortCancelOrChangedBody()throws {
        struct Read:Hashable {
            let offset:UInt64
            let length:Int
        }
        enum Fault:CaseIterable, Equatable {case short,cancel,changed}
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture(extraFiles:72)
        XCTAssertGreaterThan(f.plan.orderedPaths.count,64)
        let first=try build(f,root:root),second=try build(f,root:root)
        XCTAssertLessThan(first.1.count,16*1024*1024)
        XCTAssertEqual(first.1,second.1)
        XCTAssertEqual(first.0.sha256,second.0.sha256)
        let archive=first.1
        var trace=[Read]()
        try Codec.verifyArchive(f.plan,physicalBytes:UInt64(archive.count),cancellation:.init(),readAt:{offset,n in
            trace.append(.init(offset:offset,length:n))
            return archive.subdata(in:Int(offset)..<(Int(offset)+n))
        })
        // Only the repeated history chunk is read once as a stored member
        // and twice in the logical file. No magic physical offset or count.
        let repeated=Dictionary(grouping:trace.indices,by:{trace[$0]}).values.filter{$0.count==3}
        XCTAssertEqual(repeated.count,1)
        let selected=try XCTUnwrap(repeated.first)
        XCTAssertGreaterThan(trace[selected[0]].length,1)
        for chosen in [selected[0],selected[2]] {
            for fault in Fault.allCases {
                let token=ChunkedBackupRepository.ReceiptProofCancellation()
                var index=0,injected=false
                XCTAssertThrowsError(try Codec.verifyArchive(f.plan,physicalBytes:UInt64(archive.count),
                    cancellation:.init(token),readAt:{offset,n in
                        let current=index;index+=1
                        var data=archive.subdata(in:Int(offset)..<(Int(offset)+n))
                        guard current==chosen else {return data}
                        XCTAssertEqual(Read(offset:offset,length:n),trace[chosen])
                        injected=true
                        switch fault {
                        case .short:return Data(data.dropLast())
                        case .cancel:token.cancel()
                        case .changed:data[data.startIndex] ^= 0x80
                        }
                        return data
                    })) {error in
                    if fault == .short {XCTAssertEqual(error as? Codec.Failure,.invalidArchive)}
                    if fault == .cancel {XCTAssertTrue(error is CancellationError)}
                }
                XCTAssertTrue(injected)
                XCTAssertEqual(archive,first.1)
                XCTAssertEqual(hash(archive),first.0.sha256)
            }
        }
    }

    func testIndependentParserRejectsGeometryAliasesCRCAndPayloadDefects()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture(),archive=try build(f,root:root).1
        XCTAssertNoThrow(try verify(f,archive))
        let eocd=archive.count-22
        let firstCentral=u32(archive,eocd+16),firstLocal=u32(archive,firstCentral+42)
        let secondCentral=firstCentral+46+u16(archive,firstCentral+28)
        let thirdCentral=secondCentral+46+u16(archive,secondCentral+28)
        let secondLocal=u32(archive,secondCentral+42),thirdLocal=u32(archive,thirdCentral+42)
        var bad=[Data]()
        // Truncation, trailing bytes, EOCD false count / ZIP64, hidden gap
        // through shifted local offset, unknown method/flags/attributes,
        // central/local consistent wrong CRC, and corrupted payload.
        bad.append(Data(archive.dropLast()));bad.append(archive+Data([0]))
        for index in [eocd+8,eocd+10,eocd+16,firstCentral+42,firstCentral+10,firstLocal+6,firstCentral+38] {
            var d=archive;d[index]^=0x01;bad.append(d)
        }
        var zip64=archive
        for i in (eocd+8)..<(eocd+12) {zip64[i]=0xff}
        bad.append(zip64)
        var crc=archive;crc[firstCentral+16]^=1;crc[firstLocal+14]^=1;bad.append(crc)
        var payload=archive;payload[secondLocal+30+u16(archive,secondLocal+26)]^=0x80;bad.append(payload)
        // Duplicate canonical chunk name in both headers, rather than a
        // mere malformed name. The actual manifest expects distinct entries.
        let nameLength=u16(archive,secondCentral+28)
        XCTAssertEqual(nameLength,u16(archive,thirdCentral+28))
        let name=archive.subdata(in:(secondCentral+46)..<(secondCentral+46+nameLength))
        var duplicate=archive
        duplicate.replaceSubrange((thirdCentral+46)..<(thirdCentral+46+nameLength),with:name)
        duplicate.replaceSubrange((thirdLocal+30)..<(thirdLocal+30+nameLength),with:name)
        bad.append(duplicate)
        // Canonical names have bounded ASCII lowercase hex; reject even
        // locally/centrally consistent traversal/alternate names.
        var alias=archive;alias[secondCentral+46]=0x2e;alias[secondLocal+30]=0x2e;bad.append(alias)
        for invalid in bad {XCTAssertThrowsError(try verify(f,invalid))}
        // Even a caller plan whose encoded descriptor lies about CRC and a
        // locally/centrally matching bad checksum must fail recomputation.
        var lied=f.chunks
        let member=lied[0]
        lied[0] = .init(path:member.path,bytes:member.bytes,crc32:member.crc32 ^ 1,sha256:member.sha256)
        let lie=try Codec.makePlan(metadata:f.metadata,chunks:lied,cancellation:.init())
        var consistentWrong=archive
        consistentWrong[secondCentral+16]^=1;consistentWrong[secondLocal+14]^=1
        XCTAssertThrowsError(try Codec.verifyArchive(lie,physicalBytes:UInt64(consistentWrong.count),
            cancellation:.init(),readAt:{offset,n in consistentWrong.subdata(in:Int(offset)..<(Int(offset)+n))}))
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        var reads=0
        XCTAssertThrowsError(try Codec.verifyArchive(f.plan,physicalBytes:UInt64(archive.count),
            cancellation:.init(token),readAt:{offset,n in
                reads+=1;if reads==4{token.cancel()}
                return archive.subdata(in:Int(offset)..<(Int(offset)+n))
            })) {XCTAssertTrue($0 is CancellationError)}
    }

    func testDecodedLogicalReadbackRejectsCorrectEncodedDigestWithWrongChunkOrWholeHash()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        for f in [try fixture(wrongLogicalChunk:true),try fixture(wrongFileHash:true)] {
            try withOutput(root){url,parent,handle,stamp in
                XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                    cancellation:.init(),availableBytes:{Int64.max},memberBody:{try self.body(f,$0)}))
                // All encoded member checks and writes completed. The
                // decoded logical proof, not ZIP packaging alone, refused.
                XCTAssertEqual(UInt64(try Data(contentsOf:url).count),f.plan.physicalBytes)
            }
        }
    }

    func testPlanRejectsDuplicateUnknownAliasedPathsAndPhysicalZIP64Bounds()throws {
        let f=try fixture(),cancel=Codec.Cancellation()
        var duplicate=f.chunks;duplicate[1]=duplicate[0]
        XCTAssertThrowsError(try Codec.makePlan(metadata:f.metadata,chunks:duplicate,cancellation:cancel))
        var unknown=f.chunks
        unknown[0] = .init(path:"chunks/../"+String(repeating:"a",count:64),bytes:unknown[0].bytes,
                            crc32:unknown[0].crc32,sha256:unknown[0].sha256)
        XCTAssertThrowsError(try Codec.makePlan(metadata:f.metadata,chunks:unknown,cancellation:cancel))
        // Count ceiling is independently enforced before reading member bodies.
        XCTAssertThrowsError(try Codec.makePlan(metadata:f.metadata,
            chunks:Array(repeating:f.chunks[0],count:PortableChunkedBackup.maximumPhysicalEntries),cancellation:cancel))
        let h=String(repeating:"a",count:64)
        let aliasFiles=f.snapshot.files+[
            .init(path:"captures/A/first.bin",bytes:1,sha256:h,chunks:[h]),
            .init(path:"captures/a/second.bin",bytes:1,sha256:h,chunks:[h])]
        let alias=ChunkedBackupRepository.Snapshot(version:1,id:"alias",createdAt:Date(),files:aliasFiles)
        XCTAssertThrowsError(try Codec.makePlan(metadata:JSONEncoder().encode(alias),chunks:f.chunks,cancellation:cancel))
        // A 4 GiB logical history with incompressible raw-record sizes is
        // within the logical cap but cannot fit the physical ZIP32 ceiling.
        // No 4 GiB allocation: this is only a bounded exact metadata plan.
        let names=(0..<16_384).map{ i -> String in
            let suffix=String(i,radix:16);return String(repeating:"0",count:64-suffix.count)+suffix
        }
        let size=Int64(ChunkedBackupRepository.chunkSize)
        let snapshot=ChunkedBackupRepository.Snapshot(version:1,id:"physical-bound",createdAt:Date(),files:[
            .init(path:"manifest.json",bytes:size,sha256:h,chunks:[names[0]]),
            .init(path:"persisted-records.plist",bytes:size,sha256:h,chunks:[names[1]]),
            .init(path:"history.sqlite",bytes:size*Int64(names.count),sha256:h,chunks:names)])
        XCTAssertNoThrow(try PortableChunkedBackup.validateLayout(snapshot))
        let members=names.map{Codec.Member(path:path($0),bytes:UInt64(size+1),crc32:0,sha256:h)}
        XCTAssertThrowsError(try Codec.makePlan(metadata:JSONEncoder().encode(snapshot),chunks:members,cancellation:cancel)) {
            XCTAssertEqual($0 as? Codec.Failure,.invalidPlan)
        }
    }

    func testLowSpaceCancellationAndMismatchedSupplierNeverReturnProof()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        try withOutput(root){url,parent,handle,stamp in
            XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(),availableBytes:{0},memberBody:{_ in XCTFail("No body before admission");return Data()})) {
                XCTAssertEqual($0 as? Codec.Failure,.insufficientSpace)
            }
            XCTAssertEqual(try Data(contentsOf:url).count,0)
            let progress=Progress(totalUnitCount:0);progress.cancel()
            XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(progress:progress),availableBytes:{Int64.max},memberBody:{try self.body(f,$0)})) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertEqual(try Data(contentsOf:url).count,0)
        }
        try withOutput(root){url,parent,handle,stamp in
            XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(),availableBytes:{Int64.max},memberBody:{name in
                    var data=try self.body(f,name)
                    if name != PortableChunkedBackup.marker {data[data.startIndex]^=1}
                    return data
                })) {XCTAssertEqual($0 as? Codec.Failure,.invalidPlan)}
            XCTAssertGreaterThan(try Data(contentsOf:url).count,0)
            XCTAssertLessThan(UInt64(try Data(contentsOf:url).count),f.plan.physicalBytes)
        }
        try withOutput(root){_,parent,handle,stamp in
            let token=ChunkedBackupRepository.ReceiptProofCancellation()
            XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(token),availableBytes:{Int64.max},memberBody:{name in
                    if name != PortableChunkedBackup.marker {token.cancel()}
                    return try self.body(f,name)
                })) {XCTAssertTrue($0 is CancellationError)}
        }
    }

    func testMetadataRecordCountCapacityAndFinalCancellationStopPartialProof()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let many=try fixture(extraFiles:80)
        XCTAssertLessThan(many.plan.physicalBytes,16*1024*1024)
        XCTAssertGreaterThan(many.plan.orderedPaths.count,64)
        try withOutput(root){url,parent,handle,stamp in
            var supplied=0,checks=0
            XCTAssertThrowsError(try Codec.buildAndVerify(many.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(),availableBytes:{
                    checks+=1;return checks==1 ? Int64.max:0
                },memberBody:{name in supplied+=1;return try self.body(many,name)})) {
                    XCTAssertEqual($0 as? Codec.Failure,.insufficientSpace)
                }
            XCTAssertEqual(checks,2);XCTAssertEqual(supplied,64)
            XCTAssertGreaterThan(try Data(contentsOf:url).count,0)
            XCTAssertLessThan(UInt64(try Data(contentsOf:url).count),many.plan.physicalBytes)
        }
        let f=try fixture()
        for progressCancellation in [false,true] {
            try withOutput(root){_,parent,handle,stamp in
                let token=ChunkedBackupRepository.ReceiptProofCancellation()
                let progress=Progress(totalUnitCount:0)
                var completeChecks=0
                XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                    cancellation:.init(token,progress:progress),availableBytes:{
                        var s=stat()
                        if fstat(handle.fileDescriptor,&s)==0,UInt64(s.st_size)==f.plan.physicalBytes {
                            completeChecks+=1
                            if completeChecks==2 {
                                if progressCancellation {progress.cancel()} else {token.cancel()}
                            }
                        }
                        return Int64.max
                    },memberBody:{try self.body(f,$0)})) {XCTAssertTrue($0 is CancellationError)}
                XCTAssertEqual(completeChecks,2)
            }
        }
    }

    func testOriginalCreatorBindingRejectsReplacementBeforeInitialWrite()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        try withOutput(root){url,parent,handle,stamp in
            let moved=url.deletingLastPathComponent().appendingPathComponent("displaced-empty")
            try FileManager.default.moveItem(at:url,to:moved)
            let foreign=Data("do not touch".utf8);try foreign.write(to:url)
            var entered=false
            XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(),availableBytes:{Int64.max},memberBody:{_ in entered=true;return Data()})) {
                    XCTAssertEqual($0 as? Codec.Failure,.changedCreator)
                }
            XCTAssertFalse(entered)
            XCTAssertEqual(try Data(contentsOf:url),foreign)
            XCTAssertTrue(try Data(contentsOf:moved).isEmpty)
        }
    }

    func testLastOverridableProgressObservationCannotBlessReplacement()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        // Count the actual getter observations on a successful identical
        // small regular-file run, then inject at exactly its LAST one.
        // A prior implementation invoked this getter after its final live
        // creator check and could return success on the cached stamp.
        var lastQuery=0,baselineCompleteChecks=0
        try withOutput(root){_,parent,handle,stamp in
            let progress=QueryProgress(initialUnitCount:0)
            progress.onQuery={lastQuery+=1}
            _=try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(progress:progress),availableBytes:{
                    var s=stat()
                    if fstat(handle.fileDescriptor,&s)==0,UInt64(s.st_size)==f.plan.physicalBytes {baselineCompleteChecks+=1}
                    return Int64.max
                },memberBody:{try self.body(f,$0)})
            progress.onQuery=nil
        }
        XCTAssertGreaterThan(lastQuery,0);XCTAssertEqual(baselineCompleteChecks,2)
        try withOutput(root){url,parent,handle,stamp in
            let progress=QueryProgress(initialUnitCount:0)
            let foreign=Data("foreign last query".utf8)
            let moved=url.deletingLastPathComponent().appendingPathComponent("displaced-last-query")
            var query=0,completeChecks=0,injected:Error?,changed=false
            progress.onQuery={
                query+=1
                if query==lastQuery {
                    do {
                        XCTAssertEqual(completeChecks,2)
                        try FileManager.default.moveItem(at:url,to:moved)
                        try foreign.write(to:url)
                        changed=true
                    } catch {injected=error}
                }
            }
            defer {progress.onQuery=nil}
            XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(progress:progress),availableBytes:{
                    var s=stat()
                    if fstat(handle.fileDescriptor,&s)==0,UInt64(s.st_size)==f.plan.physicalBytes {completeChecks+=1}
                    return Int64.max
                },memberBody:{try self.body(f,$0)})) {
                    XCTAssertEqual($0 as? Codec.Failure,.changedCreator)
                }
            XCTAssertTrue(changed);XCTAssertNil(injected)
            XCTAssertEqual(query,lastQuery);XCTAssertEqual(completeChecks,2)
            XCTAssertEqual(try Data(contentsOf:url),foreign)
            XCTAssertEqual(UInt64(try Data(contentsOf:moved).count),f.plan.physicalBytes)
        }
    }

    func testLastPostReadbackCallbackCannotBlessReplacedOrMutatedArchive()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        for replace in [false,true] {
            try withOutput(root){url,parent,handle,stamp in
                var completeChecks=0,injected:Error?,didInject=false,displaced:URL?,original=Data()
                let sentinel=Data("unowned replacement".utf8)
                XCTAssertThrowsError(try Codec.buildAndVerify(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                    cancellation:.init(),availableBytes:{
                        var s=stat()
                        if fstat(handle.fileDescriptor,&s)==0,UInt64(s.st_size)==f.plan.physicalBytes {
                            completeChecks+=1
                            // First completed-capacity callback precedes
                            // independent parsing/decoded readback. Second
                            // is the last callback, after that proof.
                            if completeChecks==2 {
                                do {
                                    original=try Data(contentsOf:url)
                                    if replace {
                                        let moved=url.deletingLastPathComponent().appendingPathComponent("displaced.zip")
                                        try FileManager.default.moveItem(at:url,to:moved)
                                        try sentinel.write(to:url);displaced=moved
                                    } else {
                                        let foreign=try FileHandle(forWritingTo:url)
                                        defer {try? foreign.close()}
                                        let first=try XCTUnwrap(original.first)
                                        try foreign.write(contentsOf:Data([first ^ 0xff]))
                                        try foreign.seek(toOffset:0);try foreign.write(contentsOf:Data([first]))
                                        try foreign.synchronize();try foreign.close()
                                        let times=[s.st_atimespec,s.st_mtimespec]
                                        guard times.withUnsafeBufferPointer({t in
                                            url.path.withCString{utimensat(AT_FDCWD,$0,t.baseAddress,0)}
                                        })==0 else {throw FixtureError.missing}
                                        var after=stat()
                                        guard lstat(url.path,&after)==0 else {throw FixtureError.missing}
                                        XCTAssertEqual(after.st_ino,s.st_ino)
                                        XCTAssertEqual(after.st_mtimespec.tv_sec,s.st_mtimespec.tv_sec)
                                        XCTAssertEqual(after.st_mtimespec.tv_nsec,s.st_mtimespec.tv_nsec)
                                        XCTAssertTrue(after.st_ctimespec.tv_sec != s.st_ctimespec.tv_sec
                                            || after.st_ctimespec.tv_nsec != s.st_ctimespec.tv_nsec)
                                        XCTAssertEqual(try Data(contentsOf:url),original)
                                    }
                                    didInject=true
                                } catch {injected=error}
                            }
                        }
                        return Int64.max
                    },memberBody:{try self.body(f,$0)})) {
                        XCTAssertEqual($0 as? Codec.Failure,.changedCreator)
                    }
                XCTAssertNil(injected);XCTAssertTrue(didInject);XCTAssertEqual(completeChecks,2)
                // This codec grants no cleanup authority; both unknown
                // replacement and original displaced bytes are preserved.
                if replace {
                    XCTAssertEqual(try Data(contentsOf:url),sentinel)
                    XCTAssertEqual(try Data(contentsOf:XCTUnwrap(displaced)),original)
                } else {XCTAssertEqual(try Data(contentsOf:url),original)}
            }
        }
    }

    private func sample(_ unix:Int)->V18Sample {
        V18Sample(header:BandRecordHeader(version:18,flags:0,recordIndex:UInt32(unix),unix:UInt32(unix),subsecQ15:0),
            heartRate:63,rrIntervalsMS:[943,951],dynamicAccelG:0.02,gravityXG:nil,gravityYG:nil,gravityZG:nil,
            stepCounter:12,stepCadence:nil,activityClass:nil,skinTempC:nil,tempAux1C:nil,tempAux2C:nil,
            sleepStateByte:nil,sleepState:nil,cardiacFlags:nil,hrQualityFlags:nil,spo2CandidateRaw:nil,
            spo2CandidatePct:nil,spo2CandidateKind:.absent,signalQualityLogVariance:nil,psnrB:nil,psnrA:nil)
    }

    func testActualAutomaticProducerCrossReadsExistingPortableImporterWithDatedOnlyRows()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let support=root.appendingPathComponent("support",isDirectory:true)
        let documents=root.appendingPathComponent("documents",isDirectory:true)
        for dir in [support,documents] {try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)}
        let suite="DatedZIP32-"+UUID().uuidString
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer {defaults.removePersistentDomain(forName:suite)}
        defaults.set(Data("[]".utf8),forKey:BandMetricsStorage.daysKey)
        let db=try HistoryDatabase(url:support.appendingPathComponent("strap-history-v18.sqlite"))
        try db.commit([sample(100)])
        let repository=ChunkedBackupRepository(root:support.appendingPathComponent("daily-backups/repository",isDirectory:true))
        var published:DailyLocalBackup.VerifiedSnapshot?
        let proof=try BackupCaptureVerification.prepare(directory:nil,database:db,registry:[:])
        _=try PersistenceDiagnostics.write(support:support,documents:documents,
            preferenceSource:{.defaults(defaults)},destinationDirectory:root,fullBackup:true,
            defaults:defaults,backupCaptureVerification:proof,packager:{folder,manifest in
                let verified=try DailyLocalBackup.publishVerifiedSnapshot(folder:folder,manifest:manifest,
                    repository:repository,now:Date().addingTimeInterval(-120))
                published=verified
                return repository.root.appendingPathComponent("snapshots/"+verified.identity.id+".json")
            })
        let verified=try XCTUnwrap(published)
        try DailyLocalBackup.recordVerified(verified,defaults:defaults)
        let receipt=try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        let originalReceipt=try XCTUnwrap(defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey))
        let snapshot=try XCTUnwrap(repository.snapshots().first(where:{$0.id==receipt.identity.id}))
        let markerFile=repository.root.appendingPathComponent("snapshots/"+snapshot.id+".json")
        let metadata=try Data(contentsOf:markerFile)
        let cancel=Codec.Cancellation()
        let names=Set(snapshot.files.flatMap(\.chunks)).sorted(by:>)
        var chunks=[Codec.Member](),bodies=[PortableChunkedBackup.marker:metadata]
        for name in names {
            let memberPath=path(name)
            let bytes=try Data(contentsOf:repository.root.appendingPathComponent(memberPath))
            chunks.append(try Codec.describeChunk(named:name,encoded:bytes,cancellation:cancel))
            bodies[memberPath]=bytes
        }
        let plan=try Codec.makePlan(metadata:metadata,chunks:chunks,cancellation:cancel)
        // The synthetic source advances after its actual dated receipt.
        try db.commit([sample(200)])
        try withOutput(root){url,parent,handle,stamp in
            let result=try Codec.buildAndVerify(plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:cancel,availableBytes:{ChunkedBackupRepository.freeBytes(root)},memberBody:{name in
                    try XCTUnwrap(bodies[name])
                })
            XCTAssertEqual(result.archiveBytes,plan.physicalBytes)
            // Native library and actual existing importer independently
            // read the exact test-only, unrenamed output. This is not the
            // descriptor proof or a real device restore/ownership action.
            let archive=try Archive(url:url,accessMode:.read)
            XCTAssertEqual(Array(archive).map(\.path),plan.orderedPaths)
            XCTAssertTrue(Array(archive).allSatisfy{$0.type == .file})
            let preview=try StrapBackup.inspect(url)
            defer {StrapBackup.discard(preview)}
            XCTAssertTrue(preview.isDisposable)
            XCTAssertEqual(preview.manifest.createdAt,receipt.innerCreatedAt)
            XCTAssertEqual(preview.manifest.database?.rows,1)
            XCTAssertEqual(preview.manifest.database?.oldestUnix,100)
            XCTAssertEqual(preview.manifest.database?.latestUnix,100)
            for entry in snapshot.files {
                let restored=preview.folder.appendingPathComponent(entry.path)
                let record=try PersistenceDiagnostics.fileRecord(restored,relativePath:entry.path)
                XCTAssertEqual(Int64(record.bytes),entry.bytes)
                XCTAssertEqual(record.sha256,entry.sha256)
            }
            let old=try HistoryDatabase(url:preview.folder.appendingPathComponent("history.sqlite"),readOnly:true)
            XCTAssertEqual(try old.samples(from:0,through:1000).map(\.unix),[100])
            XCTAssertEqual(try Data(contentsOf:url).count,Int(result.archiveBytes))
            XCTAssertEqual(hash(try Data(contentsOf:url)),result.sha256)
        }
        XCTAssertEqual(try db.samples(from:0,through:1000).map(\.unix),[100,200])
        XCTAssertEqual(try repository.verifyAndIdentify(snapshot.id),receipt.identity)
        XCTAssertEqual(try Data(contentsOf:markerFile),metadata)
        XCTAssertEqual(defaults.data(forKey:DailyLocalBackup.verifiedReceiptKey),originalReceipt)
    }

    func testSequentialLiteralDedupeAndRevocationOfEscapedWriterClosures()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        for mutate in [false,true] {
            try withOutput(root){url,parent,handle,stamp in
                var escapedNext:Codec.NextMember?,escapedAppend:Codec.AppendMember?,escapedCompare:Codec.CompareMember?
                var last=stamp,transitions=0
                let execute={
                    try Codec.testBuildAndVerifySequential(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                        cancellation:.init(),availableBytes:{Int64.max},
                        willWrite:{expected in
                            XCTAssertEqual(expected,last)
                            XCTAssertEqual(try Codec.observeHeldStamp(handle),last)
                        },didWrite:{before,after in
                            XCTAssertEqual(before,last);XCTAssertEqual(after.node,stamp.node)
                            XCTAssertGreaterThan(after.bytes,before.bytes);last=after;transitions+=1
                        },produce:{next,append,compare in
                            escapedNext=next;escapedAppend=append;escapedCompare=compare
                            while let path=try next() {
                                let body=try self.body(f,path)
                                try append(path,body)
                                if path != PortableChunkedBackup.marker {
                                    var repeated=body
                                    if mutate {repeated[repeated.startIndex]^=1}
                                    try compare(path,repeated)
                                }
                            }
                        })
                }
                if mutate {
                    XCTAssertThrowsError(try execute()) {
                        XCTAssertEqual($0 as? Codec.Failure,.invalidArchive)
                    }
                } else {
                    let result=try execute()
                    XCTAssertEqual(result.originalFinalStamp,last)
                    XCTAssertEqual(result.sha256,hash(try Data(contentsOf:url)))
                }
                XCTAssertGreaterThan(transitions,0)
                let next=try XCTUnwrap(escapedNext),append=try XCTUnwrap(escapedAppend),compare=try XCTUnwrap(escapedCompare)
                XCTAssertThrowsError(try next())
                XCTAssertThrowsError(try append("foreign",Data([1])))
                XCTAssertThrowsError(try compare("foreign",Data([1])))
            }
        }
    }

    func testSequentialReentrantWriterDenialCannotBeCaughtIntoSuccess()throws {
        let root=try root();defer {try? FileManager.default.removeItem(at:root)}
        let f=try fixture()
        try withOutput(root){_,parent,handle,stamp in
            var escaped:Codec.NextMember?,attempted=false
            XCTAssertThrowsError(try Codec.testBuildAndVerifySequential(f.plan,parentFD:parent,creator:handle,expectedCreator:stamp,
                cancellation:.init(),availableBytes:{Int64.max},
                willWrite:{_ in
                    if let escaped,!attempted {
                        attempted=true
                        XCTAssertThrowsError(try escaped())
                    }
                },didWrite:{_,_ in},produce:{next,append,_ in
                    escaped=next
                    while let path=try next() {try append(path,try self.body(f,path))}
                })) {XCTAssertEqual($0 as? Codec.Failure,.changedCreator)}
            XCTAssertTrue(attempted)
        }
    }

}

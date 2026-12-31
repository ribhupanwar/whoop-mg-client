import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Phase B1 only: read-only checks on an already private, exclusively owned
/// local restore stage and a proposed capture mapping. Nothing in this type
/// confers authority to activate, create, move, remove, restore, or publish.
/// In particular SQLite's immutable reader opens a pathname, not our file
/// descriptor. Matching descriptor/path stamps and digests before/after the
/// read cannot exclude a transient swap-and-restore by another writer. Phase
/// B2 must prove exclusive stage ownership and revalidate actual destinations.
enum RestoreCaptureOriginReadOnlyAdmission {
    typealias P = RestoreCaptureOriginPlanner
    enum Failure: Error, Equatable {
        case malformed, receiptMismatch, changed, capacity, mappingMismatch
    }

    static let maximumManifestBytes = 32 * 1024 * 1024
    static let maximumMarkerBytes = 4096
    static let maximumJournalBytes = 32 * 1024 * 1024
    // Cap explicit descriptor reads, not SQLite's internal page IO. The
    // latter is independently constrained by the exact bounded history
    // file, quick-check/census limits, and the cancellation progress handler.
    static let maximumReadBytes: Int64 = 32 * 1024 * 1024 * 1024
    private static let readPiece = 1024 * 1024

    struct Identity: Codable, Equatable, Sendable {
        let bytes: Int64
        let sha256: String
        var planner: P.Identity { .init(bytes: bytes, sha256: sha256) }
        var valid: Bool { bytes >= 0 && P.digestValid(sha256) }
    }
    struct Node: Codable, Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        fileprivate init(_ s: stat) {
            device = UInt64(truncatingIfNeeded: s.st_dev)
            inode = UInt64(truncatingIfNeeded: s.st_ino)
        }
    }
    struct Stamp: Codable, Equatable, Sendable {
        let node: Node
        let bytes: Int64
        let modifiedSeconds: Int64
        let modifiedNanos: Int64
        let changeSeconds: Int64
        let changeNanos: Int64

        fileprivate init?(_ s: stat) {
            guard (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), s.st_nlink == 1,
                  let bytes = Int64(exactly: s.st_size), bytes >= 0 else { return nil }
            node = Node(s)
            self.bytes = bytes
            #if canImport(Darwin)
            modifiedSeconds = Int64(s.st_mtimespec.tv_sec); modifiedNanos = Int64(s.st_mtimespec.tv_nsec)
            changeSeconds = Int64(s.st_ctimespec.tv_sec); changeNanos = Int64(s.st_ctimespec.tv_nsec)
            #else
            modifiedSeconds = Int64(s.st_mtim.tv_sec); modifiedNanos = Int64(s.st_mtim.tv_nsec)
            changeSeconds = Int64(s.st_ctim.tv_sec); changeNanos = Int64(s.st_ctim.tv_nsec)
            #endif
        }
        var modifiedUnix: Double { Double(modifiedSeconds) + Double(modifiedNanos) / 1_000_000_000 }
    }

    /// Captured earlier by an owning stage operation, not inferred from a
    /// manifest, a receipt's self-declared fields or an arbitrary directory.
    /// B1 validates this expectation but never returns an ownership lease.
    struct ExpectedStage: Equatable, Sendable {
        let stageID: UUID
        let root: Node
        let manifest: Identity
        let stageMarker: Identity
        let preflightMarker: Identity
        let history: Identity?
    }
    private struct StageMarker: Decodable {
        let version: Int
        let stageID: UUID
    }
    private struct PreflightMarker: Decodable {
        let version: Int
        let stageID: UUID
        let manifestSHA256: String
        let history: Identity?
    }
    struct Advisory {
        let expectation: ExpectedStage
        // The source archive's captured date, not verification or restore date.
        let capturedAt: Date
        let captureRecords: [String: Identity]
        let sourceStamps: [String: Stamp]
        let census: P.Census
        let proposed: [P.Proposed]
        // No file-creation/cleanup list, live source authority or commit token.
    }

    private static func check(_ cancelled: () -> Bool) throws {
        if cancelled() { throw CancellationError() }
    }
    private static func parts(_ path: String) throws -> [String] {
        guard path.utf8.count <= 1024 else { throw Failure.malformed }
        let fields = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !fields.isEmpty, fields.count <= 16, fields.allSatisfy(P.safeComponent) else { throw Failure.malformed }
        return fields
    }
    private static func directoryNode(_ fd: Int32) -> Node? {
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }
        return Node(s)
    }
    private static func fileStamp(_ fd: Int32) -> Stamp? {
        var s = stat()
        guard fstat(fd, &s) == 0 else { return nil }
        return Stamp(s)
    }

    /// A stat observation for an owning caller or a synthetic fixture. This
    /// is deliberately not a reservation, ownership lease, or restore receipt.
    static func observeRoot(_ url: URL) throws -> Node {
        guard url.isFileURL, url.path.utf8.count <= 4096, !url.path.utf8.contains(0) else { throw Failure.malformed }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.changed }
        defer { close(fd) }
        guard let node = directoryNode(fd) else { throw Failure.changed }
        return node
    }

    private final class Reader {
        let url: URL
        let fd: Int32
        let root: Node
        private var directories = [String: Node]()
        private var directoryTextBytes = 0

        init(_ url: URL, expected: Node) throws {
            guard url.isFileURL, url.path.utf8.count <= 4096, !url.path.utf8.contains(0) else { throw Failure.malformed }
            let opened = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard opened >= 0 else { throw Failure.changed }
            guard RestoreCaptureOriginReadOnlyAdmission.directoryNode(opened) == expected else {
                close(opened); throw Failure.changed
            }
            self.url = url; fd = opened; root = expected
        }
        deinit { close(fd) }

        func checkRoot() throws {
            guard RestoreCaptureOriginReadOnlyAdmission.directoryNode(fd) == root,
                  try RestoreCaptureOriginReadOnlyAdmission.observeRoot(url) == root else { throw Failure.changed }
        }

        func openFile(_ path: String) throws -> (FileHandle, Stamp) {
            let fields = try RestoreCaptureOriginReadOnlyAdmission.parts(path)
            guard let name = fields.last else { throw Failure.malformed }
            var current = dup(fd)
            guard current >= 0 else { throw Failure.changed }
            defer { close(current) }
            var prefix = ""
            for part in fields.dropLast() {
                prefix += (prefix.isEmpty ? "" : "/") + part
                let next = part.withCString { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                guard next >= 0 else { throw Failure.changed }
                guard let node = RestoreCaptureOriginReadOnlyAdmission.directoryNode(next), node.device == root.device else {
                    close(next); throw Failure.changed
                }
                if let previous = directories[prefix] {
                    guard previous == node else { close(next); throw Failure.changed }
                } else {
                    guard directories.count < P.maxFiles,
                          prefix.utf8.count <= P.maxTextBytes - directoryTextBytes else {
                        close(next); throw Failure.capacity
                    }
                    directoryTextBytes += prefix.utf8.count
                    directories[prefix] = node
                }
                close(current); current = next
            }
            let opened = name.withCString { openat(current, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard opened >= 0 else { throw Failure.changed }
            guard let stamp = RestoreCaptureOriginReadOnlyAdmission.fileStamp(opened),
                  stamp.node.device == root.device else {
                close(opened); throw Failure.changed
            }
            return (FileHandle(fileDescriptor: opened, closeOnDealloc: true), stamp)
        }

        func checkPath(_ path: String, stamp expected: Stamp) throws {
            let (file, stamp) = try openFile(path)
            defer { try? file.close() }
            guard stamp == expected else { throw Failure.changed }
        }

        /// The source-inventory namespace is observation metadata only in
        /// the producer/outer map, never an actual staged directory or file.
        /// Hold an unexpected physical object (including a symlink) untouched.
        func requireNonmaterializedSourceInventory(cancelled: () -> Bool) throws {
            try RestoreCaptureOriginReadOnlyAdmission.check(cancelled)
            var s = stat()
            let rc = "source-inventory".withCString { fstatat(fd, $0, &s, AT_SYMLINK_NOFOLLOW) }
            guard rc != 0, errno == ENOENT else { throw Failure.receiptMismatch }
            // Also reject a physical case alias on a case-sensitive volume.
            // Enumerate only the pinned root; never open an observation path.
            let enumerationFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard enumerationFD >= 0 else { throw Failure.changed }
            guard let stream = fdopendir(enumerationFD) else { close(enumerationFD); throw Failure.changed }
            defer { closedir(stream) }
            let reserved = Array("source-inventory".utf8)
            var count = 0
            while true {
                try RestoreCaptureOriginReadOnlyAdmission.check(cancelled)
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw Failure.changed }
                    return
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { Array($0.prefix(while: { $0 != 0 })) }
                if name == [46] || name == [46, 46] { continue }
                guard !name.isEmpty, count < P.maxFiles + 4 else { throw Failure.capacity }
                count += 1
                if name.count == reserved.count {
                    let folded = name.map { (65...90).contains($0) ? $0 + 32 : $0 }
                    guard folded != reserved else { throw Failure.receiptMismatch }
                }
            }
        }

        func requireAbsentHistory() throws {
            for name in ["history.sqlite", "history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal"] {
                var s = stat()
                let rc = name.withCString { fstatat(fd, $0, &s, AT_SYMLINK_NOFOLLOW) }
                guard rc != 0, errno == ENOENT else { throw Failure.changed }
            }
        }
    }

    /// Reopen only in the same app-owned private staging tree after the
    /// stage owner recorded exact independently verified descriptor stamps.
    /// This is a final observation, not a capability for arbitrary paths.
    static func requireOwnedStageStamps(root: URL, expectedRoot: Node, stamps: [String: Stamp]) throws {
        guard stamps.count <= P.maxFiles + 4 else { throw Failure.capacity }
        let reader = try Reader(root, expected: expectedRoot)
        var text = 0
        for path in stamps.keys.sorted() {
            guard let stamp = stamps[path], path.utf8.count <= P.maxTextBytes - text else { throw Failure.capacity }
            text += path.utf8.count
            try reader.checkPath(path, stamp: stamp)
        }
        try reader.checkRoot()
    }

    /// Strictly bounded local staging marker read, never archive metadata.
    static func readOwnedSmallRecord(root: URL, expectedRoot: Node, path: String, maximum: Int) throws -> Data {
        guard maximum > 0, maximum <= maximumManifestBytes else { throw Failure.capacity }
        let reader = try Reader(root, expected: expectedRoot)
        let (handle, stamp) = try reader.openFile(path)
        defer { try? handle.close() }
        guard stamp.bytes > 0, stamp.bytes <= Int64(maximum), let size = Int(exactly: stamp.bytes) else {
            throw Failure.capacity
        }
        var bytes = Data()
        bytes.reserveCapacity(size)
        while bytes.count < size {
            guard let piece = try handle.read(upToCount: min(readPiece, size - bytes.count)),
                  !piece.isEmpty, piece.count <= size - bytes.count else { throw Failure.changed }
            bytes.append(piece)
        }
        guard fileStamp(handle.fileDescriptor) == stamp else { throw Failure.changed }
        try reader.checkPath(path, stamp: stamp)
        try reader.checkRoot()
        try boundedManifestJSON(bytes, cancelled: { false })
        return bytes
    }

    /// An existing private destination is positive only when its held
    /// descriptor and complete bytes match the original archived identity.
    static func observeExactLocalCapture(documents: URL, path: String, expected: Identity) throws -> P.StableFile {
        try observeExactLocalCaptureStamp(documents: documents, path: path, expected: expected).0
    }

    static func observeExactLocalCaptureStamp(documents: URL, path: String, expected: Identity) throws -> (P.StableFile, Stamp) {
        guard try P.replayVisibleBasename(path) != nil else { throw Failure.malformed }
        let root = try observeRoot(documents)
        let reader = try Reader(documents, expected: root)
        let (handle, stamp) = try reader.openFile(path)
        defer { try? handle.close() }
        var budget = ReadBudget(remaining: maximumReadBytes)
        _ = try readExact(handle, stamp: stamp, identity: expected, collect: false, budget: &budget, cancelled: { false })
        try reader.checkPath(path, stamp: stamp)
        try reader.checkRoot()
        return (.init(identity: expected.planner, modifiedUnix: stamp.modifiedUnix, closed: true), stamp)
    }

    /// Same-path active raw publication: a successful observation comes
    /// only from the original exclusive creator held through the rename and
    /// the immediate pinned final entry check. It is NOT a deletion receipt.
    struct ActivePublication {
        let path: String
        let identity: Identity
        let root: Node
        let parents: [Node]
        let birth: Stamp
        let published: Stamp
    }

    private static func activeFields(_ path: String) throws -> [String] {
        guard try P.replayVisibleBasename(path) != nil else { throw Failure.malformed }
        return try parts(path)
    }
    private static func absent(_ fd: Int32, _ leaf: String) throws {
        var status = stat()
        let code = leaf.withCString { fstatat(fd, $0, &status, AT_SYMLINK_NOFOLLOW) }
        guard code != 0, errno == ENOENT else { throw Failure.changed }
    }
    private static func requireEntry(_ fd: Int32, _ leaf: String, _ expected: Stamp) throws {
        var status = stat()
        let code = leaf.withCString { fstatat(fd, $0, &status, AT_SYMLINK_NOFOLLOW) }
        guard code == 0, Stamp(status) == expected else { throw Failure.changed }
    }

    private static func activeDestinationRoot(_ url: URL, create: Bool) throws -> (FileHandle, Node) {
        let parent = url.deletingLastPathComponent(), leaf = url.lastPathComponent
        guard P.safeComponent(leaf), url.isFileURL else { throw Failure.malformed }
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else { throw Failure.changed }
        defer { close(parentFD) }
        guard let parentNode = directoryNode(parentFD) else { throw Failure.changed }
        var fd = leaf.withCString { openat(parentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        if fd < 0, errno == ENOENT, create {
            // A competing or uncertain creator is a HOLD, not an adopted
            // directory. No created path is removed on any error.
            guard leaf.withCString({ mkdirat(parentFD, $0, mode_t(0o700)) }) == 0 else { throw Failure.changed }
            fd = leaf.withCString { openat(parentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        }
        guard fd >= 0 else { throw Failure.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let node = directoryNode(fd), node.device == parentNode.device,
              try observeRoot(parent) == parentNode, try observeRoot(url) == node else { throw Failure.changed }
        return (handle, node)
    }

    private static func activeEndParent(root: Int32, fields: [String], create: Bool) throws -> (FileHandle, [Node]) {
        guard let rootNode = directoryNode(root), fields.count >= 2 else { throw Failure.changed }
        var current = dup(root)
        guard current >= 0 else { throw Failure.changed }
        var nodes = [rootNode]
        do {
            for component in fields.dropLast() {
                var next = component.withCString { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                if next < 0, errno == ENOENT, create {
                    guard component.withCString({ mkdirat(current, $0, mode_t(0o700)) }) == 0 else { throw Failure.changed }
                    next = component.withCString { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                }
                guard next >= 0 else { throw Failure.changed }
                guard let node = directoryNode(next), node.device == rootNode.device else {
                    close(next)
                    throw Failure.changed
                }
                nodes.append(node)
                close(current)
                current = next
            }
            return (FileHandle(fileDescriptor: current, closeOnDealloc: true), nodes)
        } catch {
            close(current)
            throw error
        }
    }

    /// Preserve the exact already verified source modification time on the
    /// original exclusive creator, not on a later pathname observation.
    /// Historical owner-confirmed consent covers a closed file's mtime;
    /// neither wall-clock time nor a new historical checkpoint is valid.
    private static func preserveVerifiedModification(_ fd: Int32, birth: Stamp,
                                                     source: Stamp, byteCount: Int64) throws {
        var status = stat()
        guard fstat(fd, &status) == 0, let current = Stamp(status),
              current.node == birth.node, current.bytes == byteCount,
              let seconds = time_t(exactly: source.modifiedSeconds),
              let nanos = Int(exactly: source.modifiedNanos),
              (0..<1_000_000_000).contains(nanos) else { throw Failure.changed }
        // Preserve the newly created file's current access time; only
        // the observed source mtime is transferred, at native precision.
        #if canImport(Darwin)
        let access = status.st_atimespec
        #else
        let access = status.st_atim
        #endif
        let times = [access, timespec(tv_sec: seconds, tv_nsec: nanos)]
        let result: Int32 = times.withUnsafeBufferPointer { buffer in
            guard let address = buffer.baseAddress else { return -1 }
            return futimens(fd, address)
        }
        guard result == 0, let updated = fileStamp(fd), updated.node == birth.node,
              updated.bytes == byteCount, updated.modifiedSeconds == source.modifiedSeconds,
              updated.modifiedNanos == source.modifiedNanos else {
            // Unsupported precision or changed creator is a HOLD. Never
            // round the timestamp into a fabricated ownership receipt.
            throw Failure.changed
        }
    }

    /// A two-phase, streaming exclusive creator. The production caller
    /// immediately completes and publishes without a callback. Native
    /// synthetic tests can observe phase boundaries; no phase authorizes
    /// unlinking a temporary, final, renamed or substituted file. All bytes
    /// and the pending journal remain on any uncertain failure.
    final class ActiveRestoreCopy {
        private typealias Outer = RestoreCaptureOriginReadOnlyAdmission
        private let sourceReader: Outer.Reader
        private let input: FileHandle
        private let sourceStamp: Stamp
        private let destination: URL
        private let destinationRoot: FileHandle
        private let destinationNode: Node
        private let parent: FileHandle
        private let parents: [Node]
        private let fields: [String]
        private let path: String
        private let leaf: String
        private let temporary: String
        private let output: FileHandle
        private let birth: Stamp
        private let expected: Identity
        private var attemptedWrite = false
        private var attemptedPublish = false
        private var completed: Stamp?

        init(source: URL, expectedRoot: Node, path: String, sourceStamp: Stamp, expected: Identity,
             documents: URL, temporaryLeaf: String) throws {
            let fields = try Outer.activeFields(path)
            guard let leaf = fields.last, Outer.P.safeComponent(temporaryLeaf), temporaryLeaf != leaf,
                  expected.valid, expected.bytes > 0, expected.bytes <= Outer.maximumReadBytes,
                  sourceStamp.bytes == expected.bytes else { throw Failure.malformed }
            let reader = try Outer.Reader(source, expected: expectedRoot)
            let (input, currentSource) = try reader.openFile(path)
            guard currentSource == sourceStamp else { throw Failure.changed }
            let (root, rootNode) = try Outer.activeDestinationRoot(documents, create: true)
            guard rootNode != expectedRoot else { throw Failure.changed }
            let (parent, parents) = try Outer.activeEndParent(root: root.fileDescriptor, fields: fields, create: true)
            guard let endNode = parents.last else { throw Failure.changed }
            try Outer.absent(parent.fileDescriptor, leaf)
            try Outer.absent(parent.fileDescriptor, temporaryLeaf)
            let created = temporaryLeaf.withCString {
                openat(parent.fileDescriptor, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
            }
            guard created >= 0 else { throw Failure.changed }
            let output = FileHandle(fileDescriptor: created, closeOnDealloc: true)
            guard let birth = Outer.fileStamp(created), birth.bytes == 0, birth.node.device == rootNode.device,
                  birth.node != sourceStamp.node, birth.node != endNode, !parents.contains(birth.node) else {
                throw Failure.changed
            }
            try Outer.requireEntry(parent.fileDescriptor, temporaryLeaf, birth)
            self.sourceReader = reader; self.input = input; self.sourceStamp = sourceStamp
            self.destination = documents; destinationRoot = root; destinationNode = rootNode
            self.parent = parent; self.parents = parents; self.fields = fields; self.path = path
            self.leaf = leaf; temporary = temporaryLeaf; self.output = output; self.birth = birth; self.expected = expected
        }

        private func recheckParents() throws {
            guard Outer.directoryNode(destinationRoot.fileDescriptor) == destinationNode,
                  try Outer.observeRoot(destination) == destinationNode else { throw Failure.changed }
            let (current, nodes) = try Outer.activeEndParent(root: destinationRoot.fileDescriptor, fields: fields, create: false)
            defer { try? current.close() }
            guard nodes == parents, Outer.directoryNode(parent.fileDescriptor) == nodes.last else { throw Failure.changed }
        }
        private func checkSource() throws {
            guard Outer.fileStamp(input.fileDescriptor) == sourceStamp else { throw Failure.changed }
            try sourceReader.checkPath(path, stamp: sourceStamp)
            try sourceReader.checkRoot()
        }

        func complete() throws {
            guard !attemptedWrite, !attemptedPublish else { throw Failure.changed }
            attemptedWrite = true
            try checkSource()
            try recheckParents()
            guard Outer.fileStamp(output.fileDescriptor) == birth else { throw Failure.changed }
            try Outer.requireEntry(parent.fileDescriptor, temporary, birth)
            try input.seek(toOffset: 0)
            var count: Int64 = 0
            var digest = SHA256()
            while count < expected.bytes {
                let limit = Int(min(Int64(Outer.readPiece), expected.bytes - count))
                guard let piece = try input.read(upToCount: limit), !piece.isEmpty,
                      Int64(piece.count) <= expected.bytes - count else { throw Failure.changed }
                digest.update(data: piece)
                try output.write(contentsOf: piece)
                count += Int64(piece.count)
            }
            try checkSource()
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == expected.sha256 else {
                throw Failure.changed
            }
            guard let written = Outer.fileStamp(output.fileDescriptor), written.node == birth.node,
                  written.bytes == expected.bytes else { throw Failure.changed }
            try Outer.requireEntry(parent.fileDescriptor, temporary, written)
            try recheckParents()
            try Outer.preserveVerifiedModification(output.fileDescriptor, birth: birth,
                source: sourceStamp, byteCount: expected.bytes)
            try output.synchronize()
            guard let saved = Outer.fileStamp(output.fileDescriptor), saved.node == birth.node,
                  saved.bytes == expected.bytes, saved.modifiedSeconds == sourceStamp.modifiedSeconds,
                  saved.modifiedNanos == sourceStamp.modifiedNanos else { throw Failure.changed }
            try output.seek(toOffset: 0)
            var budget = Outer.ReadBudget(remaining: expected.bytes)
            _ = try Outer.readExact(output, stamp: saved, identity: expected, collect: false, budget: &budget, cancelled: { false })
            try Outer.requireEntry(parent.fileDescriptor, temporary, saved)
            try recheckParents()
            completed = saved
        }

        func publish() throws -> ActivePublication {
            guard let completed, !attemptedPublish else { throw Failure.changed }
            attemptedPublish = true
            try checkSource()
            try recheckParents()
            guard Outer.fileStamp(output.fileDescriptor) == completed else { throw Failure.changed }
            try Outer.requireEntry(parent.fileDescriptor, temporary, completed)
            try Outer.absent(parent.fileDescriptor, leaf)
            #if canImport(Darwin)
            let code = temporary.withCString { from in
                leaf.withCString { to in renameatx_np(parent.fileDescriptor, from, parent.fileDescriptor, to, UInt32(RENAME_EXCL)) }
            }
            guard code == 0 else { throw Failure.changed }
            #else
            // No nonexclusive fallback.
            throw Failure.changed
            #endif
            // The original writable descriptor remains held. A replacement
            // with equal bytes at the final name is not the creator.
            guard let final = Outer.fileStamp(output.fileDescriptor), final.node == birth.node,
                  final.bytes == expected.bytes, final.modifiedSeconds == completed.modifiedSeconds,
                  final.modifiedNanos == completed.modifiedNanos,
                  final.modifiedSeconds == sourceStamp.modifiedSeconds,
                  final.modifiedNanos == sourceStamp.modifiedNanos else { throw Failure.changed }
            try output.seek(toOffset: 0)
            var budget = Outer.ReadBudget(remaining: expected.bytes)
            _ = try Outer.readExact(output, stamp: final, identity: expected, collect: false, budget: &budget, cancelled: { false })
            try Outer.requireEntry(parent.fileDescriptor, leaf, final)
            try Outer.absent(parent.fileDescriptor, temporary)
            try recheckParents()
            try checkSource()
            try Outer.requireEntry(parent.fileDescriptor, leaf, final)
            return .init(path: path, identity: expected, root: destinationNode, parents: parents, birth: birth, published: final)
        }
    }

    /// Re-observe the same published creator before SQLite commit. This
    /// does not infer a deletion target, even when the digest is identical.
    static func verifyActivePublication(documents: URL, publication: ActivePublication) throws {
        let fields = try activeFields(publication.path)
        guard let name = fields.last, publication.birth.node == publication.published.node else { throw Failure.changed }
        let (root, node) = try activeDestinationRoot(documents, create: false)
        guard node == publication.root else { throw Failure.changed }
        let (parent, parents) = try activeEndParent(root: root.fileDescriptor, fields: fields, create: false)
        guard parents == publication.parents else { throw Failure.changed }
        try requireEntry(parent.fileDescriptor, name, publication.published)
        let reader = try Reader(documents, expected: node)
        let (handle, stamp) = try reader.openFile(publication.path)
        defer { try? handle.close() }
        guard stamp == publication.published else { throw Failure.changed }
        var budget = ReadBudget(remaining: publication.identity.bytes)
        _ = try readExact(handle, stamp: stamp, identity: publication.identity, collect: false, budget: &budget, cancelled: { false })
        try reader.checkPath(publication.path, stamp: stamp)
        try reader.checkRoot()
        let (again, finalParents) = try activeEndParent(root: root.fileDescriptor, fields: fields, create: false)
        defer { try? again.close() }
        guard finalParents == publication.parents else { throw Failure.changed }
        try requireEntry(parent.fileDescriptor, name, stamp)
        try requireEntry(again.fileDescriptor, name, stamp)
    }


    /// Private active-operation journal: exclusive creation and readback
    /// on its original descriptor. Never truncate or remove an unknown
    /// journal; interrupted/partial bytes remain for the recovery HOLD.
    struct ActiveJournalObservation {
        let root: Node
        let identity: Identity
        let stamp: Stamp
    }
    static func writeActiveJournal(root: URL, expectedRoot: Node, bytes: Data) throws -> ActiveJournalObservation {
        guard !bytes.isEmpty, bytes.count <= maximumJournalBytes else { throw Failure.capacity }
        let reader = try Reader(root, expected: expectedRoot)
        let leaf = "restore-journal.json"
        try absent(reader.fd, leaf)
        let fd = leaf.withCString { openat(reader.fd, $0,
            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600)) }
        guard fd >= 0 else { throw Failure.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let birth = fileStamp(fd), birth.bytes == 0, birth.node.device == expectedRoot.device,
              birth.node != expectedRoot else { throw Failure.changed }
        try requireEntry(reader.fd, leaf, birth)
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        let identity = Identity(bytes: Int64(bytes.count), sha256: PersistenceDiagnostics.digest(bytes))
        guard let completed = fileStamp(fd), completed.node == birth.node else { throw Failure.changed }
        try handle.seek(toOffset: 0)
        var budget = ReadBudget(remaining: identity.bytes)
        _ = try readExact(handle, stamp: completed, identity: identity, collect: false, budget: &budget, cancelled: { false })
        try requireEntry(reader.fd, leaf, completed)
        try reader.checkRoot()
        return .init(root: expectedRoot, identity: identity, stamp: completed)
    }

    static func verifyActiveJournal(root: URL, observation: ActiveJournalObservation) throws {
        let reader = try Reader(root, expected: observation.root)
        let (handle, stamp) = try reader.openFile("restore-journal.json")
        defer { try? handle.close() }
        guard stamp == observation.stamp else { throw Failure.changed }
        var budget = ReadBudget(remaining: observation.identity.bytes)
        _ = try readExact(handle, stamp: stamp, identity: observation.identity, collect: false, budget: &budget, cancelled: { false })
        try reader.checkPath("restore-journal.json", stamp: stamp)
        try reader.checkRoot()
    }

    private struct ReadBudget {
        var remaining: Int64
        mutating func reserve(_ bytes: Int64) throws {
            guard bytes >= 0, bytes <= remaining else { throw Failure.capacity }
            remaining -= bytes
        }
    }
    private static func readExact(_ handle: FileHandle, stamp: Stamp, identity: Identity,
                                  collect: Bool, budget: inout ReadBudget,
                                  cancelled: () -> Bool) throws -> Data {
        try check(cancelled)
        guard identity.valid, stamp.bytes == identity.bytes,
              fileStamp(handle.fileDescriptor) == stamp else { throw Failure.changed }
        try budget.reserve(identity.bytes)
        var digest = SHA256()
        var count: Int64 = 0
        var bytes = Data()
        if collect {
            guard identity.bytes <= Int64(maximumManifestBytes), let size = Int(exactly: identity.bytes) else { throw Failure.capacity }
            bytes.reserveCapacity(size)
        }
        while count < identity.bytes {
            try check(cancelled)
            let limit = Int(min(Int64(readPiece), identity.bytes - count))
            guard let piece = try handle.read(upToCount: limit), !piece.isEmpty,
                  Int64(piece.count) <= identity.bytes - count else { throw Failure.changed }
            digest.update(data: piece)
            count += Int64(piece.count)
            if collect { bytes.append(piece) }
        }
        try check(cancelled)
        guard fileStamp(handle.fileDescriptor) == stamp,
              digest.finalize().map({ String(format: "%02x", $0) }).joined() == identity.sha256 else {
            throw Failure.changed
        }
        return bytes
    }

    /// Bounded JSON grammar/duplicate-name validation before a Foundation
    /// decoder may collapse object keys. Key tokens are decoded as JSON
    /// strings, so literal and escaped-equivalent names collide at *every*
    /// object depth. Unsorted predecessor encodings remain valid; this is
    /// not a requirement for canonical JSON bytes. No whole-input copy.
    private struct UniqueJSONScanner {
        private typealias Outer = RestoreCaptureOriginReadOnlyAdmission
        let bytes: UnsafeRawBufferPointer
        let cancelled: () -> Bool
        private var index = 0
        private var syntax = 0
        private var keyBytes = 0
        private let decoder = JSONDecoder()

        init(bytes: UnsafeRawBufferPointer, cancelled: @escaping () -> Bool) {
            self.bytes = bytes; self.cancelled = cancelled
        }
        private var next: UInt8? { index < bytes.count ? bytes[index] : nil }
        private mutating func advance() throws {
            guard index < bytes.count else { throw Failure.malformed }
            if index % 4096 == 0 { try Outer.check(cancelled) }
            index += 1
        }
        private mutating func whitespace() throws {
            while let b = next, b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                try advance()
            }
        }
        private mutating func punctuation(_ expected: UInt8) throws {
            guard next == expected, syntax < 2_000_000 else { throw Failure.malformed }
            syntax += 1
            try advance()
        }
        private func digit(_ b: UInt8?) -> Bool {
            guard let b else { return false }
            return (0x30...0x39).contains(b)
        }
        private func hexDigit(_ b: UInt8?) -> Bool {
            guard let b else { return false }
            return (0x30...0x39).contains(b) || (0x41...0x46).contains(b) || (0x61...0x66).contains(b)
        }

        private mutating func quotedToken() throws -> Range<Int> {
            guard next == 0x22 else { throw Failure.malformed }
            let start = index
            try advance()
            while let b = next {
                if b == 0x22 {
                    try advance()
                    return start..<index
                }
                guard b >= 0x20 else { throw Failure.malformed }
                try advance()
                if b == 0x5C {
                    guard let escape = next else { throw Failure.malformed }
                    try advance()
                    if escape == 0x75 {
                        for _ in 0..<4 {
                            guard hexDigit(next) else { throw Failure.malformed }
                            try advance()
                        }
                    } else {
                        let escapes: [UInt8] = [0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74]
                        guard escapes.contains(escape) else {
                            throw Failure.malformed
                        }
                    }
                }
            }
            throw Failure.malformed
        }
        private mutating func key() throws -> String {
            let token = try quotedToken()
            // Actual manifest/journal/receipt field names and path keys
            // are small. Charge every decoded key, even after an object is
            // finished, and never allocate an enormous escaped key.
            guard token.count <= 16_384,
                  let value = try? decoder.decode(String.self, from: Data(bytes[token])),
                  value.utf8.count <= Outer.P.maxTextBytes - keyBytes else { throw Failure.capacity }
            keyBytes += value.utf8.count
            return value
        }
        private mutating func literal(_ token: [UInt8]) throws {
            for b in token {
                guard next == b else { throw Failure.malformed }
                try advance()
            }
        }
        private mutating func number() throws {
            if next == 0x2D { try advance() }
            guard digit(next) else { throw Failure.malformed }
            if next == 0x30 { try advance() }
            else { while digit(next) { try advance() } }
            if next == 0x2E {
                try advance()
                guard digit(next) else { throw Failure.malformed }
                while digit(next) { try advance() }
            }
            if next == 0x65 || next == 0x45 {
                try advance()
                if next == 0x2B || next == 0x2D { try advance() }
                guard digit(next) else { throw Failure.malformed }
                while digit(next) { try advance() }
            }
        }
        private mutating func value(depth: Int) throws {
            try whitespace()
            guard depth <= 64, let b = next else { throw Failure.capacity }
            switch b {
            case 0x7B:
                try object(depth: depth + 1)
            case 0x5B:
                try array(depth: depth + 1)
            case 0x22:
                _ = try quotedToken()
            case 0x74: try literal([0x74, 0x72, 0x75, 0x65])
            case 0x66: try literal([0x66, 0x61, 0x6C, 0x73, 0x65])
            case 0x6E: try literal([0x6E, 0x75, 0x6C, 0x6C])
            default:
                try number()
            }
        }
        private mutating func object(depth: Int) throws {
            guard depth <= 64 else { throw Failure.capacity }
            try punctuation(0x7B)
            try whitespace()
            if next == 0x7D { try punctuation(0x7D); return }
            var names = Set<String>()
            while true {
                try whitespace()
                let name = try key()
                // Swift String equality also conservatively rejects
                // canonically equivalent Unicode aliases.
                guard names.insert(name).inserted else { throw Failure.malformed }
                try whitespace()
                try punctuation(0x3A)
                try value(depth: depth)
                try whitespace()
                if next == 0x7D { try punctuation(0x7D); return }
                try punctuation(0x2C)
            }
        }
        private mutating func array(depth: Int) throws {
            guard depth <= 64 else { throw Failure.capacity }
            try punctuation(0x5B)
            try whitespace()
            if next == 0x5D { try punctuation(0x5D); return }
            while true {
                try value(depth: depth)
                try whitespace()
                if next == 0x5D { try punctuation(0x5D); return }
                try punctuation(0x2C)
            }
        }
        mutating func validate() throws {
            try Outer.check(cancelled)
            // Foundation accepts a UTF-8 BOM on older JSON exports. It
            // cannot contain a key; preserve that legitimate encoding.
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { index = 3 }
            try value(depth: 0)
            try whitespace()
            guard index == bytes.count else { throw Failure.malformed }
            try Outer.check(cancelled)
        }
    }

    static func requireUniqueJSONKeys(_ data: Data, cancelled: @escaping () -> Bool = { false }) throws {
        guard !data.isEmpty, data.count <= maximumManifestBytes else { throw Failure.capacity }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var scanner = UniqueJSONScanner(bytes: bytes, cancelled: cancelled)
            try scanner.validate()
        }
    }

    private static func boundedManifestJSON(_ data: Data, cancelled: @escaping () -> Bool) throws {
        try requireUniqueJSONKeys(data, cancelled: cancelled)
    }

    private static func manifestRecords(_ manifest: PersistenceDiagnostics.Manifest,
                                        cancelled: () -> Bool) throws -> [String: Identity] {
        guard manifest.formatVersion == 1, manifest.purpose == "strap-backup", manifest.scopedDiagnostic == nil,
              manifest.createdAt.timeIntervalSince1970.isFinite, manifest.files.count <= P.maxFiles else { throw Failure.malformed }
        let observedLiveSQLitePaths = Set(["strap-history-v18.sqlite", BandMetricsStorage.filename]
            .flatMap { name in ["", "-wal", "-shm"].map { "source-inventory/" + name + $0 } })
        var actual = [String: Identity]()
        var seenExact = Set<String>(), real = Set<String>()
        var parents = [String: String]()
        var textBytes = 0, parentBytes = 0
        for row in manifest.files {
            try check(cancelled)
            guard let bytes = Int64(exactly: row.bytes), bytes >= 0,
                  row.path.utf8.count <= 4096, row.sha256.utf8.count <= 64 else { throw Failure.malformed }
            let added = row.path.utf8.count + row.sha256.utf8.count
            guard added <= P.maxTextBytes - textBytes else { throw Failure.capacity }
            textBytes += added
            guard seenExact.insert(row.path).inserted else { throw Failure.malformed }
            if row.path.hasPrefix("source-inventory/") {
                // Match the e825 prior repository reader: old 64-byte
                // observation metadata remains descriptive (not digest proof);
                // the current size-only marker is reserved for six paths.
                // Bound the metadata path without applying materialized-file
                // naming/hex rules to older observations.
                guard row.path.utf8.allSatisfy({ (33...126).contains($0) }),
                      ChunkedBackupRepository.isSafe(row.path),
                      row.path.split(separator: "/").count <= 128,
                      row.sha256.utf8.count == 64 ||
                        (observedLiveSQLitePaths.contains(row.path) &&
                         row.sha256 == PersistenceDiagnostics.unreadLiveFileDigest) else { throw Failure.malformed }
                continue
            }
            let fields = try parts(row.path)
            let identity = Identity(bytes: bytes, sha256: row.sha256)
            guard StrapBackup.allowedPath(row.path), identity.valid,
                  real.insert(row.path.lowercased()).inserted else { throw Failure.malformed }
            actual[row.path] = identity
            var prefix = ""
            for component in fields.dropLast() {
                prefix += (prefix.isEmpty ? "" : "/") + component
                let folded = prefix.lowercased()
                if let old = parents[folded] {
                    guard old == prefix else { throw Failure.malformed }
                } else {
                    guard parents.count < P.maxFiles, prefix.utf8.count <= P.maxTextBytes - parentBytes else {
                        throw Failure.capacity
                    }
                    parentBytes += prefix.utf8.count
                    parents[folded] = prefix
                }
            }
        }
        try P.rejectParentFileConflicts(real, cancelled: cancelled)
        guard actual["persisted-records.plist"] != nil else { throw Failure.malformed }
        return actual
    }

    /// Verify only the exact history/capture evidence in an already accepted
    /// private stage. Other payloads still need full restore validation in B2.
    /// Local and inert observations are proposal inputs, not native destination
    /// verification. No actual destination or existing live data is opened.
    static func provePrivateStage(root: URL, expected: ExpectedStage,
                                  locals: [String: P.Local], existingInert: [String: [P.InertReceipt]],
                                  readBudget: Int64 = RestoreCaptureOriginReadOnlyAdmission.maximumReadBytes,
                                  cancelled: @escaping () -> Bool = { false }) throws -> Advisory {
        try check(cancelled)
        guard readBudget >= 0, readBudget <= maximumReadBytes,
              locals.count <= P.maxFiles, existingInert.count <= P.maxFiles else { throw Failure.capacity }
        guard expected.manifest.valid, expected.stageMarker.valid, expected.preflightMarker.valid,
              (1...Int64(maximumManifestBytes)).contains(expected.manifest.bytes),
              (1...Int64(maximumMarkerBytes)).contains(expected.stageMarker.bytes),
              (1...Int64(maximumMarkerBytes)).contains(expected.preflightMarker.bytes),
              expected.history?.valid ?? true else { throw Failure.receiptMismatch }
        let reader = try Reader(root, expected: expected.root)
        try reader.requireNonmaterializedSourceInventory(cancelled: cancelled)
        var budget = ReadBudget(remaining: readBudget)
        var stamps = [String: Stamp]()

        func proof(_ path: String, identity: Identity, collect: Bool) throws -> Data {
            let (handle, stamp) = try reader.openFile(path)
            defer { try? handle.close() }
            let bytes = try readExact(handle, stamp: stamp, identity: identity, collect: collect,
                                      budget: &budget, cancelled: cancelled)
            try reader.checkPath(path, stamp: stamp)
            stamps[path] = stamp
            return bytes
        }

        let manifestBytes = try proof("manifest.json", identity: expected.manifest, collect: true)
        let markerBytes = try proof("restore-stage.json", identity: expected.stageMarker, collect: true)
        let preflightBytes = try proof("restore-preflight.json", identity: expected.preflightMarker, collect: true)
        try boundedManifestJSON(manifestBytes, cancelled: cancelled)
        try requireUniqueJSONKeys(markerBytes, cancelled: cancelled)
        try requireUniqueJSONKeys(preflightBytes, cancelled: cancelled)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        let marker = try decoder.decode(StageMarker.self, from: markerBytes)
        let preflight = try decoder.decode(PreflightMarker.self, from: preflightBytes)
        guard marker.version == 1, preflight.version == 1, marker.stageID == expected.stageID,
              preflight.stageID == expected.stageID, preflight.manifestSHA256 == expected.manifest.sha256,
              preflight.history == expected.history else { throw Failure.receiptMismatch }
        let records = try manifestRecords(manifest, cancelled: cancelled)
        guard records["history.sqlite"] == expected.history else { throw Failure.receiptMismatch }
        let captures = records.filter { $0.key.hasPrefix("captures/") }
        // Reject a declared over-budget capture/history proof before streaming
        // large files. The actual reader still charges each individual read.
        var required: Int64 = 0
        func include(_ amount: Int64) throws {
            guard amount >= 0, amount <= budget.remaining - required else { throw Failure.capacity }
            required += amount
        }
        if let history = expected.history {
            try include(history.bytes); try include(history.bytes)
        }
        for record in captures.values {
            try check(cancelled); try include(record.bytes)
        }

        let census: P.Census
        if let history = expected.history {
            let (handle, stamp) = try reader.openFile("history.sqlite")
            defer { try? handle.close() }
            _ = try readExact(handle, stamp: stamp, identity: history, collect: false,
                              budget: &budget, cancelled: cancelled)
            try reader.checkPath("history.sqlite", stamp: stamp)
            try reader.checkRoot()
            // Path-based immutable SQLite read. Before/after descriptor checks
            // are observations only; no exclusive filesystem authority here.
            census = try HistoryDatabase.readRestoreCaptureOriginCensus(
                privateArchive: root.appendingPathComponent("history.sqlite"), shouldCancel: cancelled)
            try check(cancelled)
            try reader.checkPath("history.sqlite", stamp: stamp)
            try handle.seek(toOffset: 0)
            _ = try readExact(handle, stamp: stamp, identity: history, collect: false,
                              budget: &budget, cancelled: cancelled)
            try reader.checkPath("history.sqlite", stamp: stamp)
            stamps["history.sqlite"] = stamp
        } else {
            try reader.requireAbsentHistory()
            census = .init(schema: .absent, authorityJournalClear: false, rows: [])
        }

        var inputs = [P.InputFile]()
        for path in captures.keys.sorted() {
            try check(cancelled)
            guard let identity = captures[path] else { throw Failure.malformed }
            _ = try proof(path, identity: identity, collect: false)
            guard let stamp = stamps[path] else { throw Failure.changed }
            inputs.append(.init(path: path, manifest: identity.planner,
                                verifiedPrivateCopy: .init(identity: identity.planner,
                                                         modifiedUnix: stamp.modifiedUnix, closed: true)))
        }
        let proposed = try P.plan(files: inputs, census: census, locals: locals,
                                  existingInert: existingInert, manifestSHA256: expected.manifest.sha256,
                                  cancelled: cancelled)
        for path in stamps.keys.sorted() {
            try check(cancelled)
            guard let stamp = stamps[path] else { throw Failure.changed }
            try reader.checkPath(path, stamp: stamp)
        }
        if expected.history == nil { try reader.requireAbsentHistory() }
        try reader.requireNonmaterializedSourceInventory(cancelled: cancelled)
        try reader.checkRoot()
        try check(cancelled)
        return .init(expectation: expected, capturedAt: manifest.createdAt, captureRecords: captures,
                     sourceStamps: stamps, census: census, proposed: proposed)
    }

    // This versioned map describes proposed capture destinations only. It is
    // not StrapBackup.Journal, contains no created-file list/owner lease, and
    // can never authorize deletion or rollback. B2 needs a separate durable,
    // exact identity receipt for each file it actually creates.
    private struct MappingEntry: Codable {
        let sourcePath: String
        let targetPath: String
        let identity: Identity
        let sourceStamp: Stamp
        let purpose: String
        let originIDs: [String]
    }
    private struct MappingV2: Codable {
        let version: Int
        let restoreToken: UUID
        let stageID: UUID
        let root: Node
        let manifest: Identity
        let history: Identity?
        let stageMarker: Identity
        let preflightMarker: Identity
        let manifestStamp: Stamp
        let historyStamp: Stamp?
        let stageMarkerStamp: Stamp
        let preflightMarkerStamp: Stamp
        let entries: [MappingEntry]
    }

    static func versionTwoMappingBytes(for advisory: Advisory, restoreToken: UUID,
                                       cancelled: () -> Bool = { false }) throws -> Data {
        try check(cancelled)
        let e = advisory.expectation
        guard advisory.proposed.count <= P.maxFiles,
              advisory.proposed.count == advisory.captureRecords.count,
              advisory.sourceStamps.count <= P.maxFiles + 4 else { throw Failure.mappingMismatch }
        var expectedStampPaths = Set(advisory.captureRecords.keys)
        expectedStampPaths.formUnion(["manifest.json", "restore-stage.json", "restore-preflight.json"])
        if e.history != nil { expectedStampPaths.insert("history.sqlite") }
        guard Set(advisory.sourceStamps.keys) == expectedStampPaths else { throw Failure.mappingMismatch }
        func boundStamp(_ path: String, _ identity: Identity) throws -> Stamp {
            guard identity.valid, let stamp = advisory.sourceStamps[path], stamp.bytes == identity.bytes,
                  stamp.node.device == e.root.device else { throw Failure.mappingMismatch }
            return stamp
        }
        let manifestStamp = try boundStamp("manifest.json", e.manifest)
        let stageMarkerStamp = try boundStamp("restore-stage.json", e.stageMarker)
        let preflightMarkerStamp = try boundStamp("restore-preflight.json", e.preflightMarker)
        let historyStamp: Stamp?
        if let history = e.history { historyStamp = try boundStamp("history.sqlite", history) }
        else { historyStamp = nil }
        var sources = Set<String>(), foldedSources = Set<String>(), targets = Set<String>()
        var entries = [MappingEntry]()
        var receiptCount = 0
        // Conservative encoded-size bound: ASCII path escaping at most 2x,
        // plus fixed Codable keys/integer fields and per-origin fixed digest.
        var estimated = 4096
        for item in advisory.proposed.sorted(by: { $0.sourcePath < $1.sourcePath }) {
            try check(cancelled)
            guard let identity = advisory.captureRecords[item.sourcePath], identity.valid,
                  sources.insert(item.sourcePath).inserted,
                  foldedSources.insert(item.sourcePath.lowercased()).inserted,
                  targets.insert(item.targetPath.lowercased()).inserted,
                  item.inertReceipts.count <= P.maxFiles - receiptCount else { throw Failure.mappingMismatch }
            receiptCount += item.inertReceipts.count
            let stamp = try boundStamp(item.sourcePath, identity)
            let sp = try parts(item.sourcePath), tp = try parts(item.targetPath)
            guard sp.first == "captures", tp.first == "captures",
                  StrapBackup.allowedPath(item.sourcePath), StrapBackup.allowedPath(item.targetPath) else {
                throw Failure.mappingMismatch
            }
            let purpose: String
            switch item.disposition {
            case .eligibleNewCanonical: purpose = "canonical-new-candidate"
            case .eligibleExistingCanonical: purpose = "canonical-existing-untouched"
            case .unrelated: purpose = "unrelated-capture"
            case .quarantine: purpose = "quarantine-candidate"
            case .retainInert: purpose = "inert-retained"
            }
            switch item.disposition {
            case .eligibleNewCanonical, .eligibleExistingCanonical:
                guard item.targetPath == item.sourcePath, item.inertReceipts.isEmpty,
                      try P.replayVisibleBasename(item.sourcePath) != nil else { throw Failure.mappingMismatch }
            case .unrelated:
                guard item.targetPath == item.sourcePath, item.inertReceipts.isEmpty,
                      try P.replayVisibleBasename(item.sourcePath) == nil,
                      sp.count >= 2, sp[1].lowercased() != P.namespace else { throw Failure.mappingMismatch }
            case .quarantine:
                guard item.inertReceipts.count == 1 else { throw Failure.mappingMismatch }
                let expected = try P.inertReceipt(path: item.sourcePath, identity: identity.planner,
                                                   originalManifestSHA256: advisory.expectation.manifest.sha256)
                guard item.inertReceipts.first == expected, item.targetPath == P.inertPath(expected) else {
                    throw Failure.mappingMismatch
                }
            case .retainInert:
                guard item.targetPath == item.sourcePath, !item.inertReceipts.isEmpty else { throw Failure.mappingMismatch }
            }
            var originIDs = Set<String>()
            for receipt in item.inertReceipts {
                try check(cancelled)
                guard receipt.raw == identity.planner,
                      try P.inertReceipt(path: receipt.originalPath, identity: receipt.raw,
                                         originalManifestSHA256: receipt.originalManifestSHA256) == receipt,
                      P.inertPath(receipt) == item.targetPath,
                      originIDs.insert(receipt.originID).inserted else { throw Failure.mappingMismatch }
            }
            guard originIDs.count <= P.maxFiles else { throw Failure.capacity }
            let addition = 1024 + 2 * (item.sourcePath.utf8.count + item.targetPath.utf8.count) + originIDs.count * 80
            guard addition <= maximumJournalBytes - estimated else { throw Failure.capacity }
            estimated += addition
            entries.append(.init(sourcePath: item.sourcePath, targetPath: item.targetPath, identity: identity,
                                 sourceStamp: stamp, purpose: purpose, originIDs: originIDs.sorted()))
        }
        guard sources == Set(advisory.captureRecords.keys) else { throw Failure.mappingMismatch }
        try P.rejectParentFileConflicts(foldedSources, cancelled: cancelled)
        try P.rejectParentFileConflicts(targets, cancelled: cancelled)
        let mapping = MappingV2(version: 2, restoreToken: restoreToken, stageID: e.stageID, root: e.root,
                               manifest: e.manifest, history: e.history, stageMarker: e.stageMarker,
                               preflightMarker: e.preflightMarker, manifestStamp: manifestStamp,
                               historyStamp: historyStamp, stageMarkerStamp: stageMarkerStamp,
                               preflightMarkerStamp: preflightMarkerStamp, entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(mapping)
        guard bytes.count <= maximumJournalBytes else { throw Failure.capacity }
        try check(cancelled)
        return bytes
    }

    /// Do not decode untrusted paths, infer missing v2 fields, or accept older
    /// versions. Only the exact freshly rederived canonical map is accepted.
    /// Validation returns no removal targets or mutation authority.
    static func validateVersionTwoMapping(_ bytes: Data, against advisory: Advisory,
                                          restoreToken: UUID, cancelled: () -> Bool = { false }) throws {
        try check(cancelled)
        guard !bytes.isEmpty, bytes.count <= maximumJournalBytes else { throw Failure.capacity }
        let expected = try versionTwoMappingBytes(for: advisory, restoreToken: restoreToken, cancelled: cancelled)
        guard bytes == expected else { throw Failure.mappingMismatch }
        try check(cancelled)
    }
}

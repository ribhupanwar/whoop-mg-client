import Foundation
import CryptoKit
import zlib
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Isolated backup-only normalization foundation. No live writer, scheduler,
/// restore, or publication caller is admitted here. The original vault is
/// read only; compressed evidence is represented by its exact decoded bytes
/// in the already-supported raw .json backup interchange format.
enum BackupVaultNormalization {
    struct Limits {
        let encodedBytes: Int64
        let decodedBytes: Int64
        let totalDecodedBytes: Int64
        let totalEncodedBytes: Int64
        let files: Int

        // Raw + compressed counterparts can both exist. Bound all encoded
        // source reads, including those producing tiny logical payloads.
        static var maximumEncodedWork: Int64 {
            Int64(PortableChunkedBackup.maximumLogicalBytes) * 2 + 1024 * 1024 * 1024
        }

        init(encodedBytes: Int64, decodedBytes: Int64, totalDecodedBytes: Int64,
             files: Int, totalEncodedBytes: Int64 = Limits.maximumEncodedWork) {
            self.encodedBytes = encodedBytes; self.decodedBytes = decodedBytes
            self.totalDecodedBytes = totalDecodedBytes; self.files = files
            self.totalEncodedBytes = totalEncodedBytes
        }

        static var standard: Self {
            let raw = Int64(StrapBackup.manualZIPMaxEntryBytes)
            return .init(encodedBytes: Int64(compressBound(uLong(raw))),
                decodedBytes: raw, totalDecodedBytes: Int64(PortableChunkedBackup.maximumLogicalBytes),
                files: StrapBackup.manualZIPMaxEntries)
        }

        var valid: Bool {
            encodedBytes > 0 && decodedBytes > 0 && totalDecodedBytes >= decodedBytes
                && totalEncodedBytes > 0 && totalEncodedBytes <= Self.maximumEncodedWork
                && files > 0 && files <= StrapBackup.manualZIPMaxEntries
                && encodedBytes <= Self.standard.encodedBytes
                && decodedBytes <= Self.standard.decodedBytes
                && totalDecodedBytes <= Self.standard.totalDecodedBytes
        }
    }

    enum Failure: LocalizedError {
        case unsupported, corrupt, budget, changed, occupied, capacity, protectionUnavailable
        var errorDescription: String? {
            // No filename, content hash, source identifier or local path.
            switch self {
            case .unsupported: return "Recovery vault evidence format is unsupported."
            case .corrupt: return "Recovery vault evidence could not be verified."
            case .budget: return "Recovery vault verification exceeded supported limits."
            case .changed: return "Recovery vault evidence changed during verification."
            case .occupied: return "Private recovery-vault preparation is unavailable."
            case .capacity: return "Insufficient private staging capacity for recovery-vault evidence."
            case .protectionUnavailable: return "Native protection or backup exclusion could not be verified."
            }
        }
    }

    struct LogicalRecord: Equatable, Sendable {
        let name: String
        let bytes: Int64
        let sha256: String
    }

    struct Leaf: Equatable {
        let source: String
        let raw: String
        let claimedDigest: String?
        let compressed: Bool

        fileprivate init(source: String, raw: String, claimedDigest: String?, compressed: Bool) {
            self.source = source; self.raw = raw; self.claimedDigest = claimedDigest
            self.compressed = compressed
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            Data(lhs.source.utf8) == Data(rhs.source.utf8) && Data(lhs.raw.utf8) == Data(rhs.raw.utf8)
                && lhs.claimedDigest == rhs.claimedDigest && lhs.compressed == rhs.compressed
        }
    }

    static func leaf(_ name: String) throws -> Leaf {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw Failure.unsupported }
        let compressed = name.hasSuffix(".json.zlib")
        let raw = compressed ? String(name.dropLast(5)) : name
        guard raw.hasSuffix(".json"), StrapBackup.allowedPath("sleep-recovery/" + raw)
        else { throw Failure.unsupported }
        // Legacy raw names remain opaque and compatible. Only the exact
        // normal producer key + lowercase SHA-256 names qualify compressed
        // evidence; never interpret its decoded bytes as JSON or physiology.
        var claimed: String?
        for key in SleepRecoveryVault.keys.union(["strap.live.rr.samples.v1"]) {
            let prefix = key + "-"
            guard raw.hasPrefix(prefix) else { continue }
            let digest = String(raw.dropFirst(prefix.count).dropLast(5))
            if digest.utf8.count == 64 && digest.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) { claimed = digest }
        }
        if compressed {
            guard claimed != nil, name.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw Failure.unsupported }
        }
        return .init(source: name, raw: raw, claimedDigest: claimed, compressed: compressed)
    }

    // Conservative Foundation case folding plus NFC, not a claim that
    // every local/provider filesystem uses this exact collation contract.
    private static func checkedAliasKey(_ name: String) -> Data {
        let folded = name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
        return Data(folded.precomposedStringWithCanonicalMapping.utf8)
    }

    private static let chunkBytes = 64 * 1024
    private static func terminalCheck() throws {
        if Task<Never, Never>.isCancelled { throw CancellationError() }
    }
    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Exactly one zlib stream, no trailing/concatenated records, no
    /// truncation, checked encoded/decoded sizes, bounded buffers. The sink
    /// receives only candidate bytes; they have NO authority before this
    /// function and the held-file identity checks complete.
    static func stream(leaf: Leaf, encodedSize: Int64, limits: Limits,
                       read: (Int) throws -> Data, consume: (Data) throws -> Void,
                       check: () throws -> Void = {}) throws -> LogicalRecord {
        // Even a same-file internal fabricated value cannot widen admission.
        guard try Self.leaf(leaf.source) == leaf else { throw Failure.unsupported }
        guard limits.valid, encodedSize >= 0, encodedSize <= limits.totalEncodedBytes,
              encodedSize <= (leaf.compressed ? limits.encodedBytes : limits.decodedBytes),
              !leaf.compressed || encodedSize > 0 else { throw Failure.budget }
        var hash = SHA256(), decoded: Int64 = 0, encoded: Int64 = 0
        func accept(_ data: Data) throws {
            guard Int64(data.count) <= limits.decodedBytes - decoded else { throw Failure.budget }
            try check()
            hash.update(data: data)
            try consume(data)
            decoded += Int64(data.count)
        }
        var state = z_stream()
        if leaf.compressed {
            guard inflateInit_(&state, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw Failure.corrupt }
        }
        defer { if leaf.compressed { inflateEnd(&state) } }
        var finished = false
        var output = [UInt8](repeating: 0, count: chunkBytes)
        while encoded < encodedSize {
            try check()
            let maximum = Int(min(Int64(chunkBytes), encodedSize - encoded))
            let input = try read(maximum)
            guard !input.isEmpty, input.count <= maximum else { throw Failure.corrupt }
            encoded += Int64(input.count)
            if !leaf.compressed {
                try accept(input)
                continue
            }
            guard !finished else { throw Failure.corrupt }
            try input.withUnsafeBytes { (inputBuffer: UnsafeRawBufferPointer) in
                guard let base = inputBuffer.bindMemory(to: Bytef.self).baseAddress
                else { throw Failure.corrupt }
                state.next_in = UnsafeMutablePointer(mutating: base)
                state.avail_in = uInt(input.count)
                defer { state.next_in = nil; state.avail_in = 0 }
                while true {
                    let before = state.avail_in
                    let result: (Int32, Int) = output.withUnsafeMutableBufferPointer { buffer in
                        state.next_out = buffer.baseAddress
                        state.avail_out = uInt(chunkBytes)
                        let status = inflate(&state, Z_NO_FLUSH)
                        let produced = chunkBytes - Int(state.avail_out)
                        state.next_out = nil
                        state.avail_out = 0
                        return (status, produced)
                    }
                    try check()
                    if result.1 > 0 {
                        try autoreleasepool { try accept(Data(output.prefix(result.1))) }
                    }
                    if result.0 == Z_STREAM_END {
                        // No trailing byte in this read or later input.
                        guard state.avail_in == 0, encoded == encodedSize else { throw Failure.corrupt }
                        finished = true
                        break
                    }
                    if result.0 == Z_BUF_ERROR && state.avail_in == 0 && result.1 == 0 { break }
                    guard result.0 == Z_OK, before != state.avail_in || result.1 > 0
                    else { throw Failure.corrupt }
                    if state.avail_in == 0 && result.1 < chunkBytes { break }
                }
            }
        }
        guard encoded == encodedSize, (try read(1)).isEmpty,
              !leaf.compressed || finished else { throw Failure.corrupt }
        let digest = hex(hash.finalize())
        if let claim = leaf.claimedDigest, claim != digest { throw Failure.corrupt }
        return .init(name: leaf.raw, bytes: decoded, sha256: digest)
    }

    fileprivate struct Stamp: Equatable {
        let device: UInt64, inode: UInt64, mode: mode_t, links: UInt64, bytes: Int64
        let msec: Int64, mnano: Int64, csec: Int64, cnano: Int64

        init?(_ value: stat, directory: Bool) {
            guard (value.st_mode & mode_t(S_IFMT)) == mode_t(directory ? S_IFDIR : S_IFREG),
                  value.st_uid == geteuid(), value.st_ino != 0,
                  let size = Int64(exactly: value.st_size), size >= 0,
                  directory || value.st_nlink == 1 else { return nil }
            device = UInt64(truncatingIfNeeded: value.st_dev)
            inode = UInt64(truncatingIfNeeded: value.st_ino)
            mode = value.st_mode; links = UInt64(value.st_nlink); bytes = size
            #if canImport(Darwin)
            msec = Int64(value.st_mtimespec.tv_sec); mnano = Int64(value.st_mtimespec.tv_nsec)
            csec = Int64(value.st_ctimespec.tv_sec); cnano = Int64(value.st_ctimespec.tv_nsec)
            #else
            msec = Int64(value.st_mtim.tv_sec); mnano = Int64(value.st_mtim.tv_nsec)
            csec = Int64(value.st_ctim.tv_sec); cnano = Int64(value.st_ctim.tv_nsec)
            #endif
        }

        func sameNode(_ other: Self) -> Bool { device == other.device && inode == other.inode }
    }

    fileprivate final class Directory {
        let url: URL, canonical: URL
        let fd: Int32
        let initial: Stamp

        init(_ url: URL, admittedFD: Int32? = nil) throws {
            guard url.isFileURL else {
                if let admittedFD { close(admittedFD) }
                throw Failure.unsupported
            }
            let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
            let descriptor = admittedFD ?? open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw Failure.changed }
            var value = stat()
            guard fstat(descriptor, &value) == 0, let stamp = Stamp(value, directory: true)
            else { close(descriptor); throw Failure.changed }
            var path = stat(), resolved = stat()
            guard url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path == canonicalURL.path,
                  lstat(url.path, &path) == 0, lstat(canonicalURL.path, &resolved) == 0,
                  Stamp(path, directory: true) == stamp, Stamp(resolved, directory: true) == stamp
            else { close(descriptor); throw Failure.changed }
            self.url = url; canonical = canonicalURL; fd = descriptor; initial = stamp
        }
        deinit { close(fd) }

        func requireBinding(expected: Stamp? = nil) throws {
            var held = stat(), path = stat(), resolved = stat()
            guard url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path == canonical.path,
                  fstat(fd, &held) == 0, lstat(url.path, &path) == 0,
                  lstat(canonical.path, &resolved) == 0,
                  let a = Stamp(held, directory: true), let b = Stamp(path, directory: true),
                  let c = Stamp(resolved, directory: true), a == b, a == c,
                  initial.sameNode(a), expected == nil || a == expected else { throw Failure.changed }
        }

        func current() throws -> Stamp {
            var value = stat()
            guard fstat(fd, &value) == 0, let stamp = Stamp(value, directory: true)
            else { throw Failure.changed }
            try requireBinding(expected: stamp)
            return stamp
        }

        func names(limit: Int) throws -> [String] {
            let enumerationFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard enumerationFD >= 0 else { throw Failure.changed }
            guard let stream = fdopendir(enumerationFD) else {
                close(enumerationFD); throw Failure.changed
            }
            defer { closedir(stream) }
            var seen = Set<Data>(), result = [String]()
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw Failure.changed }
                    return result.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
                }
                let data = withUnsafeBytes(of: &entry.pointee.d_name) { Data($0.prefix(while: { $0 != 0 })) }
                if data == Data(".".utf8) || data == Data("..".utf8) { continue }
                guard result.count < limit, seen.insert(data).inserted,
                      let name = String(data: data, encoding: .utf8), Data(name.utf8) == data
                else { throw Failure.budget }
                result.append(name)
            }
        }

        func exactNames(_ expected: [String], limit: Int) throws -> Bool {
            let actual = try names(limit: limit).map { Data($0.utf8) }
            let ordered = expected.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.map { Data($0.utf8) }
            return actual == ordered
        }

        func entry(_ name: String) throws -> Stamp {
            var value = stat()
            guard name.withCString({ fstatat(fd, $0, &value, AT_SYMLINK_NOFOLLOW) }) == 0,
                  let result = Stamp(value, directory: false) else { throw Failure.changed }
            return result
        }

        /// Opaque checked transport bytes, not a vault record or restore
        /// claim. Used only for an operation-owned completed checked ZIP.
        func hashOpaque(_ name: String, expected: Stamp, maximum: Int64,
                        check: () throws -> Void) throws -> String {
            guard expected.bytes > 0, expected.bytes <= maximum else { throw Failure.budget }
            let fd = name.withCString { openat(self.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard fd >= 0 else { throw Failure.changed }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            var value = stat(), hash = SHA256(), count: Int64 = 0
            guard fstat(fd, &value) == 0, Stamp(value, directory: false) == expected,
                  try entry(name) == expected else { throw Failure.changed }
            while count < expected.bytes {
                try check()
                let maximum = Int(min(256 * 1024, expected.bytes - count))
                let observed = try autoreleasepool { () -> Int in
                    guard let piece = try input.read(upToCount: maximum), !piece.isEmpty,
                          piece.count <= maximum else { throw Failure.corrupt }
                    hash.update(data: piece); return piece.count
                }
                count += Int64(observed)
            }
            guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw Failure.changed }
            try check()
            guard fstat(fd, &value) == 0, Stamp(value, directory: false) == expected,
                  try entry(name) == expected else { throw Failure.changed }
            return BackupVaultNormalization.hex(hash.finalize())
        }

        func read(_ leaf: Leaf, expected: Stamp, limits: Limits,
                  sink: (Data) throws -> Void, check: () throws -> Void) throws -> LogicalRecord {
            let inputFD = leaf.source.withCString { openat(fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard inputFD >= 0 else { throw Failure.changed }
            let input = FileHandle(fileDescriptor: inputFD, closeOnDealloc: true)
            defer { try? input.close() }
            var value = stat()
            guard fstat(inputFD, &value) == 0, Stamp(value, directory: false) == expected,
                  try entry(leaf.source) == expected else { throw Failure.changed }
            let result = try BackupVaultNormalization.stream(leaf: leaf, encodedSize: expected.bytes,
                limits: limits, read: { try input.read(upToCount: $0) ?? Data() },
                consume: sink, check: check)
            try check()
            guard fstat(inputFD, &value) == 0, Stamp(value, directory: false) == expected,
                  try entry(leaf.source) == expected else { throw Failure.changed }
            return result
        }
    }


    /// An observation for the pure restore collision planner, never restore
    /// authority. Actual incoming manifest/source identity is a caller gate.
    enum ExistingMember: Equatable, Sendable {
        case absent
        case observed(sourceName: String, encodedBytes: Int64, logical: LogicalRecord)
    }
    struct ExistingPair: Equatable, Sendable {
        let rawName: String
        let raw: ExistingMember
        let compressed: ExistingMember
    }
    fileprivate enum ExistingStamp: Equatable {
        case absent
        case present(Stamp)
    }

    private static func memberStamp(_ directory: Directory, name: String) throws -> ExistingStamp {
        var value = stat()
        if name.withCString({ fstatat(directory.fd, $0, &value, AT_SYMLINK_NOFOLLOW) }) != 0 {
            guard errno == ENOENT else { throw Failure.changed }
            return .absent
        }
        // A symlink, directory, nonordinary leaf, unknown owner or hardlink
        // is not a readable absence or an equivalent prior checkpoint.
        guard let stamp = Stamp(value, directory: false) else { throw Failure.changed }
        return .present(stamp)
    }

    private static func vaultDirectoryStamp(_ support: Directory) throws -> Stamp? {
        var value = stat()
        if fstatat(support.fd, "sleep-recovery", &value, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Failure.changed }
            return nil
        }
        guard let stamp = Stamp(value, directory: true) else { throw Failure.changed }
        return stamp
    }

    /// Retains the exact current support directory and, if present, vault FD
    /// for one read-only observed collision census. Not Sendable or a token
    /// to commit/activate. A future caller must establish incoming source
    /// authority and current writer exclusion, then recheck at pre-journal.
    /// Actual new writes require a separate owned transition; this proof
    /// cannot enroll a newly written destination or normalize live data.
    final class ExistingPairProof {
        let pairs: [ExistingPair]
        let wholeVaultAbsent: Bool
        private let support: Directory
        private let ancestry: NativeStage.ParentAuthority
        private let vault: Directory?
        private let vaultStamp: Stamp?
        private let names: [String]
        private let members: [String: ExistingStamp]
        private let maximumFiles: Int

        fileprivate init(pairs: [ExistingPair], support: Directory, ancestry: NativeStage.ParentAuthority,
                         vault: Directory?, vaultStamp: Stamp?, names: [String], members: [String: ExistingStamp],
                         maximumFiles: Int) {
            self.pairs = pairs; wholeVaultAbsent = vault == nil
            self.support = support; self.ancestry = ancestry; self.vault = vault; self.vaultStamp = vaultStamp
            self.names = names; self.members = members; self.maximumFiles = maximumFiles
        }

        fileprivate func sameSupport(_ other: Directory) -> Bool {
            support.initial.sameNode(other.initial)
        }

        func requireCurrent(check: () throws -> Void = {}) throws {
            do { try requireCurrentEngine(check: check) }
            catch is CancellationError { throw CancellationError() }
            catch let error as Failure { throw error }
            catch { throw Failure.changed }
        }

        private func requireCurrentEngine(check: () throws -> Void) throws {
            // Last potentially arbitrary caller observation before terminal
            // read-only bindings. Never run a committing callback inside it.
            try check()
            try ancestry.requireCurrent()
            try support.requireBinding()
            if let vault, let vaultStamp {
                guard try BackupVaultNormalization.vaultDirectoryStamp(support) == vaultStamp
                else { throw Failure.changed }
                try vault.requireBinding(expected: vaultStamp)
                guard try vault.exactNames(names, limit: maximumFiles) else { throw Failure.changed }
                for (name, expected) in members {
                    guard try BackupVaultNormalization.memberStamp(vault, name: name) == expected
                    else { throw Failure.changed }
                }
                try vault.requireBinding(expected: vaultStamp)
                guard try BackupVaultNormalization.vaultDirectoryStamp(support) == vaultStamp
                else { throw Failure.changed }
            } else {
                guard vault == nil, vaultStamp == nil,
                      try BackupVaultNormalization.vaultDirectoryStamp(support) == nil
                else { throw Failure.changed }
            }
            try support.requireBinding()
            try ancestry.requireCurrent()
        }
    }

    /// Exact targeted typed raw/comp observations through one held current
    /// support and optional vault descriptor, pinned actual app-private
    /// ancestry and byte-exact complete namespace. Only requested members'
    /// bytes/stamps are observed, never authority about unrelated evidence.
    /// No file/dir creation, mutation, restore or path-only missing inference.
    /// Expected values constrain this observation; actual incoming pinned
    /// source/manifest proof must precede any caller's restore admission.
    static func inspectExistingTypedPairs(support: URL, expected: [LogicalRecord],
                                          limits: Limits = .standard,
                                          check: () throws -> Void = {}) throws -> ExistingPairProof {
        do {
            return try inspectExistingTypedPairsEngine(support: support, expected: expected, limits: limits, check: check)
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.changed }
    }

    private static func inspectExistingTypedPairsEngine(support: URL, expected: [LogicalRecord],
                                                        limits: Limits, check: () throws -> Void)
        throws -> ExistingPairProof {
        guard support.isFileURL else { throw Failure.unsupported }
        guard limits.valid, expected.count <= limits.files else { throw Failure.budget }
        var keys = [String: Data]()
        var logicalBytes: Int64 = 0
        for record in expected {
            try check()
            let parsed = try leaf(record.name)
            guard !parsed.compressed, let digest = parsed.claimedDigest,
                  digest == record.sha256, Data(parsed.raw.utf8) == Data(record.name.utf8),
                  record.bytes >= 0, record.bytes <= limits.decodedBytes,
                  record.bytes <= limits.totalDecodedBytes - logicalBytes else { throw Failure.unsupported }
            logicalBytes += record.bytes
            for name in [record.name, record.name + ".zlib"] {
                let folded = name.precomposedStringWithCanonicalMapping.lowercased()
                guard keys.updateValue(Data(name.utf8), forKey: folded) == nil
                else { throw Failure.unsupported }
            }
        }
        try check()
        let root = try Directory(support)
        let ancestry = try NativeStage.ParentAuthority.admit(root)
        try ancestry.requireCurrent()
        guard let before = try vaultDirectoryStamp(root) else {
            let result = ExistingPairProof(pairs: expected.map {
                .init(rawName: $0.name, raw: .absent, compressed: .absent)
            }, support: root, ancestry: ancestry, vault: nil, vaultStamp: nil,
                names: [], members: [:], maximumFiles: limits.files)
            try result.requireCurrent(check: check)
            return result
        }
        let fd = openat(root.fd, "sleep-recovery", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.changed }
        let vault = try Directory(root.url.appendingPathComponent("sleep-recovery", isDirectory: true), admittedFD: fd)
        guard vault.initial == before, try vaultDirectoryStamp(root) == before else { throw Failure.changed }
        let names = try vault.names(limit: limits.files)
        let actualNames = Set(names.map { Data($0.utf8) })
        // Reject aliases of a requested typed raw/compressed lane. Unrelated
        // legacy evidence remains untouched; it is not adopted as equivalent.
        for name in names {
            try check()
            let folded = name.precomposedStringWithCanonicalMapping.lowercased()
            if let exact = keys[folded], Data(name.utf8) != exact { throw Failure.unsupported }
        }
        var stamps = [String: ExistingStamp]()
        var encodedWork: Int64 = 0
        // Bound all actual requested raw+compressed input before hashing any.
        for record in expected {
            for name in [record.name, record.name + ".zlib"] {
                try check()
                let stamp = try memberStamp(vault, name: name)
                switch stamp {
                case .absent:
                    guard !actualNames.contains(Data(name.utf8)) else { throw Failure.changed }
                case .present(let value):
                    let parsed = try leaf(name)
                    guard actualNames.contains(Data(name.utf8)),
                          value.bytes <= (parsed.compressed ? limits.encodedBytes : limits.decodedBytes),
                          value.bytes <= limits.totalEncodedBytes - encodedWork
                    else { throw Failure.budget }
                    encodedWork += value.bytes
                }
                stamps[name] = stamp
            }
        }
        func observation(_ name: String, expected: LogicalRecord) throws -> ExistingMember {
            guard let stamp = stamps[name] else { throw Failure.changed }
            switch stamp {
            case .absent: return .absent
            case .present(let existing):
                let parsed = try leaf(name)
                let logical = try vault.read(parsed, expected: existing, limits: limits, sink: { _ in }, check: check)
                guard Data(logical.name.utf8) == Data(expected.name.utf8),
                      logical.bytes == expected.bytes, logical.sha256 == expected.sha256
                else { throw Failure.corrupt }
                return .observed(sourceName: name, encodedBytes: existing.bytes, logical: logical)
            }
        }
        var pairs = [ExistingPair]()
        for record in expected {
            let raw = try observation(record.name, expected: record)
            let compressed = try observation(record.name + ".zlib", expected: record)
            pairs.append(.init(rawName: record.name, raw: raw, compressed: compressed))
        }
        let result = ExistingPairProof(pairs: pairs, support: root, ancestry: ancestry, vault: vault, vaultStamp: before,
            names: names, members: stamps, maximumFiles: limits.files)
        try result.requireCurrent(check: check)
        return result
    }


    /// Targeted incoming proof for the typed raw vault lane. Holds the
    /// actual selected/staged root, manifest identity, and vault descriptor.
    /// A verified preview/receipt is a caller prerequisite, not something
    /// this scoped check can manufacture from arbitrary expected values.
    final class IncomingTypedVaultProof {
        let manifestSHA256: String
        let capturedAt: Date
        let manifestRecords: [PersistenceDiagnostics.FileRecord]
        let logicalRecords: [LogicalRecord]
        private let root: Directory
        private let ancestry: NativeStage.ParentAuthority
        private let manifestStamp: Stamp
        private let vault: Directory?
        private let vaultStamp: Stamp?
        private let members: [String: Stamp]
        private let limits: Limits

        fileprivate init(manifestSHA256: String, capturedAt: Date,
                         manifestRecords: [PersistenceDiagnostics.FileRecord], logicalRecords: [LogicalRecord],
                         root: Directory, ancestry: NativeStage.ParentAuthority, manifestStamp: Stamp,
                         vault: Directory?, vaultStamp: Stamp?, members: [String: Stamp], limits: Limits) {
            self.manifestSHA256 = manifestSHA256; self.capturedAt = capturedAt
            self.manifestRecords = manifestRecords; self.logicalRecords = logicalRecords
            self.root = root; self.ancestry = ancestry; self.manifestStamp = manifestStamp
            self.vault = vault; self.vaultStamp = vaultStamp; self.members = members; self.limits = limits
        }

        fileprivate func sameSource(_ other: Directory) -> Bool {
            root.initial.sameNode(other.initial)
        }

        fileprivate func requireBindings() throws {
            try ancestry.requireCurrent()
            try root.requireBinding(expected: root.initial)
            guard try root.entry("manifest.json") == manifestStamp else { throw Failure.changed }
            if let vault, let vaultStamp {
                guard try BackupVaultNormalization.vaultDirectoryStamp(root) == vaultStamp
                else { throw Failure.changed }
                try vault.requireBinding(expected: vaultStamp)
                guard try vault.exactNames(logicalRecords.map(\.name), limit: limits.files)
                else { throw Failure.changed }
                for (name, stamp) in members {
                    guard try vault.entry(name) == stamp else { throw Failure.changed }
                }
                try vault.requireBinding(expected: vaultStamp)
                guard try BackupVaultNormalization.vaultDirectoryStamp(root) == vaultStamp
                else { throw Failure.changed }
            } else {
                guard vault == nil, vaultStamp == nil, logicalRecords.isEmpty,
                      try BackupVaultNormalization.vaultDirectoryStamp(root) == nil
                else { throw Failure.changed }
            }
            try root.requireBinding(expected: root.initial)
            try ancestry.requireCurrent()
        }

        func requireCurrent(check: () throws -> Void = {}) throws {
            do {
                try check()
                try requireBindings()
                // Read the exact bounded manifest and every typed raw vault
                // record again after the final external callback. Other
                // archive files remain the ordinary full restore validator's
                // responsibility; they are not verified by this scoped proof.
                _ = try BackupVaultNormalization.readManifest(root, expected: manifestStamp,
                    digest: manifestSHA256, check: BackupVaultNormalization.terminalCheck)
                if let vault {
                    for record in logicalRecords {
                        try BackupVaultNormalization.terminalCheck()
                        guard let stamp = members[record.name] else { throw Failure.changed }
                        let parsed = try BackupVaultNormalization.leaf(record.name)
                        let actual = try vault.read(parsed, expected: stamp, limits: limits,
                            sink: { _ in }, check: BackupVaultNormalization.terminalCheck)
                        guard Data(actual.name.utf8) == Data(record.name.utf8),
                              actual.bytes == record.bytes, actual.sha256 == record.sha256
                        else { throw Failure.corrupt }
                    }
                }
                try requireBindings()
            } catch is CancellationError { throw CancellationError() }
            catch let error as Failure { throw error }
            catch { throw Failure.changed }
        }
    }

    private static func canonicalDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func readManifest(_ root: Directory, expected: Stamp, digest: String,
                                     check: () throws -> Void) throws -> Data {
        guard canonicalDigest(digest), expected.bytes > 0,
              expected.bytes <= Int64(PortableChunkedBackup.maximumManifestBytes)
        else { throw Failure.budget }
        let fd = openat(root.fd, "manifest.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, Stamp(info, directory: false) == expected,
              try root.entry("manifest.json") == expected else { throw Failure.changed }
        var data = Data(), hash = SHA256()
        while Int64(data.count) < expected.bytes {
            try check()
            let limit = Int(min(Int64(chunkBytes), expected.bytes - Int64(data.count)))
            let count = try autoreleasepool { () -> Int in
                guard let piece = try handle.read(upToCount: limit), !piece.isEmpty,
                      piece.count <= limit else { throw Failure.corrupt }
                hash.update(data: piece); data.append(piece)
                return piece.count
            }
            guard count > 0 else { throw Failure.corrupt }
        }
        guard (try handle.read(upToCount: 1) ?? Data()).isEmpty,
              Int64(data.count) == expected.bytes, hex(hash.finalize()) == digest
        else { throw Failure.corrupt }
        try check()
        guard fstat(fd, &info) == 0, Stamp(info, directory: false) == expected,
              try root.entry("manifest.json") == expected else { throw Failure.changed }
        return data
    }

    /// Actual pinned source manifest and typed raw logical records only.
    /// The exact expected SHA is supplied from an independently validated
    /// preview/receipt. Existing full backup/SQLite/preferences/ownership
    /// validation and actual staged receipt remain required; no opaque raw
    /// vault record is silently inferred or omitted from this typed lane.
    static func inspectIncomingTypedVault(stagedRoot: URL, expectedManifestSHA256: String,
                                          limits: Limits = .standard,
                                          check: () throws -> Void = {}) throws -> IncomingTypedVaultProof {
        do {
            return try inspectIncomingTypedVaultEngine(stagedRoot: stagedRoot,
                expectedManifestSHA256: expectedManifestSHA256, limits: limits, check: check)
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.changed }
    }

    private static func inspectIncomingTypedVaultEngine(stagedRoot: URL, expectedManifestSHA256: String,
                                                        limits: Limits, check: () throws -> Void)
        throws -> IncomingTypedVaultProof {
        guard stagedRoot.isFileURL, limits.valid, canonicalDigest(expectedManifestSHA256)
        else { throw Failure.unsupported }
        try check()
        let root = try Directory(stagedRoot)
        let ancestry = try NativeStage.ParentAuthority.admit(root)
        try ancestry.requireCurrent()
        let manifestStamp = try root.entry("manifest.json")
        let data = try readManifest(root, expected: manifestStamp, digest: expectedManifestSHA256, check: check)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: data)
        guard manifest.formatVersion == 1, manifest.purpose == "strap-backup", manifest.scopedDiagnostic == nil,
              manifest.createdAt.timeIntervalSince1970.isFinite,
              manifest.files.count <= StrapBackup.manualZIPMaxEntries else { throw Failure.unsupported }
        var typed = [(PersistenceDiagnostics.FileRecord, LogicalRecord)]()
        var names = Set<Data>(), aliases = Set<String>()
        var total: Int64 = 0
        for row in manifest.files {
            try check()
            let foldedPath = row.path.precomposedStringWithCanonicalMapping.lowercased()
            // A case/Unicode alias cannot disappear from the vault census.
            guard foldedPath != "sleep-recovery" else { throw Failure.unsupported }
            if !foldedPath.hasPrefix("sleep-recovery/") { continue }
            guard row.path.hasPrefix("sleep-recovery/"),
                  typed.count < limits.files else { throw Failure.unsupported }
            let name = String(row.path.dropFirst("sleep-recovery/".count))
            let parsed = try leaf(name)
            guard !parsed.compressed, let claim = parsed.claimedDigest, claim == row.sha256,
                  Data(parsed.raw.utf8) == Data(name.utf8), let bytes = Int64(exactly: row.bytes),
                  bytes >= 0, bytes <= limits.decodedBytes, bytes <= limits.totalDecodedBytes - total,
                  names.insert(Data(name.utf8)).inserted,
                  aliases.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted
            else { throw Failure.unsupported }
            total += bytes
            typed.append((row, .init(name: name, bytes: bytes, sha256: claim)))
        }
        typed.sort { $0.1.name.utf8.lexicographicallyPrecedes($1.1.name.utf8) }
        let directoryStamp = try vaultDirectoryStamp(root)
        var vault: Directory?
        var members = [String: Stamp]()
        if let directoryStamp {
            let fd = openat(root.fd, "sleep-recovery", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw Failure.changed }
            let held = try Directory(root.url.appendingPathComponent("sleep-recovery", isDirectory: true),
                admittedFD: fd)
            guard held.initial == directoryStamp, try vaultDirectoryStamp(root) == directoryStamp,
                  try held.exactNames(typed.map { $0.1.name }, limit: limits.files)
            else { throw Failure.changed }
            vault = held
            var encodedWork: Int64 = 0
            // All actual raw sizes and aggregate limits before reading.
            for (_, record) in typed {
                try check()
                let stamp = try held.entry(record.name)
                guard stamp.bytes == record.bytes, stamp.bytes <= limits.totalEncodedBytes - encodedWork
                else { throw Failure.corrupt }
                encodedWork += stamp.bytes
                members[record.name] = stamp
            }
            for (_, record) in typed {
                guard let stamp = members[record.name] else { throw Failure.changed }
                let parsed = try leaf(record.name)
                let actual = try held.read(parsed, expected: stamp, limits: limits, sink: { _ in }, check: check)
                guard Data(actual.name.utf8) == Data(record.name.utf8),
                      actual.bytes == record.bytes, actual.sha256 == record.sha256
                else { throw Failure.corrupt }
            }
        } else if !typed.isEmpty {
            throw Failure.changed
        }
        let result = IncomingTypedVaultProof(manifestSHA256: expectedManifestSHA256,
            capturedAt: manifest.createdAt, manifestRecords: typed.map { $0.0 },
            logicalRecords: typed.map { $0.1 }, root: root, ancestry: ancestry,
            manifestStamp: manifestStamp, vault: vault, vaultStamp: directoryStamp,
            members: members, limits: limits)
        try check()
        try result.requireBindings()
        return result
    }

    /// A joined read-only pre-journal observation. Source and destination
    /// descriptors both remain retained; no planner/activation/commit is
    /// performed. The terminal observation is not cross-resource atomic.
    final class TypedCollisionProof {
        let incoming: IncomingTypedVaultProof
        let existing: ExistingPairProof
        fileprivate init(incoming: IncomingTypedVaultProof, existing: ExistingPairProof) {
            self.incoming = incoming; self.existing = existing
        }
        func requireCurrent(check: () throws -> Void = {}) throws {
            do {
                try check()
                try incoming.requireCurrent(check: BackupVaultNormalization.terminalCheck)
                try existing.requireCurrent(check: BackupVaultNormalization.terminalCheck)
                try incoming.requireBindings()
            } catch is CancellationError { throw CancellationError() }
            catch let error as Failure { throw error }
            catch { throw Failure.changed }
        }
    }

    static func inspectTypedRestoreCollision(stagedRoot: URL, expectedManifestSHA256: String, support: URL,
                                             limits: Limits = .standard,
                                             check: () throws -> Void = {}) throws -> TypedCollisionProof {
        do {
            guard support.isFileURL else { throw Failure.unsupported }
            let incoming = try inspectIncomingTypedVault(stagedRoot: stagedRoot,
                expectedManifestSHA256: expectedManifestSHA256, limits: limits, check: check)
            let target = try Directory(support)
            guard !incoming.sameSource(target) else { throw Failure.unsupported }
            let existing = try inspectExistingTypedPairs(support: support, expected: incoming.logicalRecords,
                limits: limits, check: check)
            // ExistingPairProof must bind the same actual target root observed
            // before pair inspection, not a path-replaced destination.
            guard existing.sameSupport(target) else { throw Failure.changed }
            try target.requireBinding()
            let result = TypedCollisionProof(incoming: incoming, existing: existing)
            try result.requireCurrent(check: check)
            return result
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.changed }
    }

    /// iOS-only isolated private reservation. An actual caller must still
    /// obtain its complete backup-folder ownership and publication contract.
    /// This adapter proves an exclusive same-parent derived stage transition;
    /// it does not adopt an arbitrary pending folder or move across volumes.
    fileprivate final class NativeStage {
        let parent: Directory
        private let authority: ParentAuthority
        let original: Directory
        let originalName: String
        private var current: Directory
        private var currentName: String
        private var owned = [String: Stamp]()
        private var ownedRootStamp: Stamp
        private var adoptionInDoubt = false

        init(authority: ParentAuthority, stage: Directory, name: String) {
            self.authority = authority; parent = authority.parent; original = stage; originalName = name
            current = stage; currentName = name; ownedRootStamp = stage.initial
        }

        private struct AncestorNode: Equatable {
            let device: UInt64, inode: UInt64
            init(_ stamp: Stamp) { device = stamp.device; inode = stamp.inode }
        }

        /// Root FD and the complete positive ancestor chain are retained as
        /// this operation's actual private-namespace admission. Re-walk the
        /// chain from the held parent at every later native authority boundary.
        final class ParentAuthority {
            let parent: Directory
            private let root: Directory
            private let nodes: [AncestorNode]

            private init(parent: Directory, root: Directory, nodes: [AncestorNode]) {
                self.parent = parent; self.root = root; self.nodes = nodes
            }

            private static func walk(parent: Directory, root: Directory) throws -> [AncestorNode] {
                try root.requireBinding(); try parent.requireBinding()
                guard parent.canonical.pathComponents.starts(with: root.canonical.pathComponents)
                else { throw Failure.changed }
                var cursor = dup(parent.fd)
                guard cursor >= 0 else { throw Failure.changed }
                defer { close(cursor) }
                var nodes = [AncestorNode]()
                for _ in 0..<128 {
                    var info = stat()
                    guard fstat(cursor, &info) == 0, let stamp = Stamp(info, directory: true)
                    else { throw Failure.changed }
                    nodes.append(AncestorNode(stamp))
                    if stamp.sameNode(root.initial) {
                        try root.requireBinding(); try parent.requireBinding()
                        return nodes
                    }
                    let next = openat(cursor, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard next >= 0 else { throw Failure.changed }
                    var above = stat()
                    guard fstat(next, &above) == 0, let ancestor = Stamp(above, directory: true),
                          !ancestor.sameNode(stamp) else { close(next); throw Failure.changed }
                    close(cursor); cursor = next
                }
                throw Failure.changed
            }

            static func admit(_ parent: Directory) throws -> ParentAuthority {
                #if os(iOS)
                let fm = FileManager.default
                let urls = [fm.temporaryDirectory] + fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                for url in urls {
                    guard let actualRoot = try? Directory(url),
                          parent.canonical.pathComponents.starts(with: actualRoot.canonical.pathComponents)
                    else { continue }
                    let nodes = try walk(parent: parent, root: actualRoot)
                    return .init(parent: parent, root: actualRoot, nodes: nodes)
                }
                throw Failure.changed
                #else
                throw Failure.protectionUnavailable
                #endif
            }

            #if DEBUG
            static func admitSyntheticTemporary(_ parent: Directory) throws -> ParentAuthority {
                let temp = try Directory(FileManager.default.temporaryDirectory)
                guard !parent.initial.sameNode(temp.initial),
                      parent.canonical.pathComponents.starts(with: temp.canonical.pathComponents)
                else { throw Failure.unsupported }
                return .init(parent: parent, root: temp, nodes: try walk(parent: parent, root: temp))
            }
            #endif

            // Source-only admission: actual sandbox Documents root,
            // never a caller-provided external location or output owner.
            static func admitActualDocuments(_ documents: Directory) throws -> ParentAuthority {
                #if os(iOS)
                guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                else { throw Failure.changed }
                let actual = try Directory(url)
                guard documents.initial.sameNode(actual.initial), documents.canonical == actual.canonical
                else { throw Failure.changed }
                return .init(parent: documents, root: actual,
                    nodes: try walk(parent: documents, root: actual))
                #else
                throw Failure.protectionUnavailable
                #endif
            }

            func requireCurrent() throws {
                guard try Self.walk(parent: parent, root: root) == nodes else { throw Failure.changed }
            }
        }

        private static func observed(_ url: URL, fd: Int32, directory: Bool,
                                     node: Stamp) throws -> Stamp {
            var held = stat(), entry = stat()
            guard fstat(fd, &held) == 0, lstat(url.path, &entry) == 0,
                  let a = Stamp(held, directory: directory), let b = Stamp(entry, directory: directory),
                  a == b, a.sameNode(node) else { throw Failure.changed }
            return a
        }

        private static func metadata(_ url: URL, fd: Int32, directory: Bool, node: Stamp,
                                     install: Bool) throws -> Stamp {
            #if os(iOS)
            let before = try observed(url, fd: fd, directory: directory, node: node)
            if install {
                do {
                    var fresh = URL(fileURLWithPath: url.path, isDirectory: directory)
                    var values = URLResourceValues(); values.isExcludedFromBackup = true
                    try fresh.setResourceValues(values)
                    let excluded = try observed(url, fd: fd, directory: directory, node: node)
                    guard directory || excluded.bytes == 0 else { throw Failure.changed }
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                        ofItemAtPath: fresh.path)
                } catch let error as Failure { throw error }
                catch { throw Failure.protectionUnavailable }
            }
            // Fresh readback; no inference from inheritance or cached setters.
            do {
                let fresh = URL(fileURLWithPath: url.path, isDirectory: directory)
                let value = try FileManager.default.attributesOfItem(atPath: fresh.path)[.protectionKey]
                let complete = (value as? FileProtectionType) == .complete
                    || (value as? String) == FileProtectionType.complete.rawValue
                let excluded = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
                guard complete, excluded == true else { throw Failure.protectionUnavailable }
            } catch let error as Failure { throw error }
            catch { throw Failure.protectionUnavailable }
            let after = try observed(url, fd: fd, directory: directory, node: node)
            guard (install ? (directory || after.bytes == 0) : after == before)
            else { throw Failure.changed }
            return after
            #else
            throw Failure.protectionUnavailable
            #endif
        }

        func protectEmptyRoot() throws {
            try authority.requireCurrent()
            try original.requireBinding()
            guard try original.names(limit: 1).isEmpty else { throw Failure.occupied }
            let protected = try Self.metadata(original.url, fd: original.fd, directory: true,
                node: original.initial, install: true)
            guard (protected.mode & mode_t(0o777)) == mode_t(0o700) else { throw Failure.changed }
            try authority.requireCurrent(); try original.requireBinding(expected: protected)
            ownedRootStamp = protected
        }

        func requireBeforeCreate() throws {
            try authority.requireCurrent()
            try current.requireBinding(expected: ownedRootStamp)
            guard try current.exactNames(Array(owned.keys), limit: owned.count) else { throw Failure.changed }
            for (name, stamp) in owned {
                guard try current.entry(name) == stamp else { throw Failure.changed }
            }
        }

        func protectCreator(name: String, fd: Int32, born: Stamp) throws -> Stamp {
            // Record only the actual original empty descriptor. If metadata
            // cannot be proved, an uncertain changed node is not cleaned up.
            guard owned[name] == nil, born.bytes == 0,
                  try current.entry(name) == born else { throw Failure.changed }
            owned[name] = born
            try current.requireBinding(); try authority.requireCurrent()
            guard try current.exactNames(Array(owned.keys), limit: owned.count) else { throw Failure.changed }
            for (member, stamp) in owned {
                guard try current.entry(member) == stamp else { throw Failure.changed }
            }
            // Root metadata may change for this exact successful creation,
            // with no arbitrary callback between the exclusive creator and
            // its enrollment. Never enroll an unexpected directory member.
            ownedRootStamp = try current.current()
            let stamp = try Self.metadata(current.url.appendingPathComponent(name), fd: fd,
                directory: false, node: born, install: true)
            guard stamp.bytes == 0, try current.entry(name) == stamp,
                  (stamp.mode & mode_t(0o777)) == mode_t(0o600) else { throw Failure.changed }
            owned[name] = stamp
            return stamp
        }

        func advanceCreator(name: String, previous: Stamp, written: Stamp) throws {
            guard owned[name] == previous, written.sameNode(previous),
                  try current.entry(name) == written else { throw Failure.changed }
            owned[name] = written
        }

        func verifyCreator(name: String, fd: Int32, expected: Stamp) throws {
            try authority.requireCurrent()
            try current.requireBinding(expected: ownedRootStamp)
            _ = try Self.metadata(current.url, fd: current.fd, directory: true,
                node: current.initial, install: false)
            guard owned[name] == expected, try current.entry(name) == expected else { throw Failure.changed }
            let stamp = try Self.metadata(current.url.appendingPathComponent(name), fd: fd,
                directory: false, node: expected, install: false)
            guard stamp == expected else { throw Failure.changed }
        }

        private static func requireAbsent(_ parent: Directory, _ name: String) throws {
            var info = stat()
            guard name.withCString({ fstatat(parent.fd, $0, &info, AT_SYMLINK_NOFOLLOW) }) != 0, errno == ENOENT
            else { throw Failure.occupied }
        }

        private func verifyFiles(in directory: Directory, url: URL, expected: [String: Stamp],
                                 records: [LogicalRecord], limits: Limits,
                                 rehash: Bool, opaqueArchive: Bool = false,
                                 check: () throws -> Void) throws {
            guard owned == expected, expected.count == records.count,
                  try directory.exactNames(records.map(\.name), limit: limits.files)
            else { throw Failure.changed }
            for record in records {
                try check()
                guard let stamp = expected[record.name], try directory.entry(record.name) == stamp,
                      stamp.bytes == record.bytes else { throw Failure.changed }
                if rehash {
                    if opaqueArchive {
                        guard try directory.hashOpaque(record.name, expected: stamp,
                            maximum: Int64(PortableChunkedBackup.maximumPhysicalZIPBytes), check: check) == record.sha256
                        else { throw Failure.changed }
                    } else {
                        let raw = try BackupVaultNormalization.leaf(record.name)
                        let verified = try directory.read(raw, expected: stamp, limits: limits, sink: { _ in }, check: check)
                        guard verified == record else { throw Failure.changed }
                    }
                }
                let fd = record.name.withCString { openat(directory.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
                guard fd >= 0 else { throw Failure.changed }
                defer { close(fd) }
                let checked = try Self.metadata(url.appendingPathComponent(record.name), fd: fd,
                    directory: false, node: stamp, install: false)
                guard checked == stamp, try directory.entry(record.name) == stamp else { throw Failure.changed }
            }
        }

        /// The original directory FD survives the exclusive rename. Observe
        /// exact old-name absence, same original native dir and current final
        /// URL, then re-read all logical bytes from the held directory. An
        /// uncertain result never enrolls the final name for cleanup.
        func renameVerified(records: [LogicalRecord], expected: [String: Stamp], limits: Limits,
                            destinationPrefix: String = "vault-verified-", opaqueArchive: Bool = false,
                            check: () throws -> Void) throws -> Directory {
            #if os(iOS)
            try check()
            try authority.requireCurrent(); try original.requireBinding(expected: ownedRootStamp)
            let before = try original.current()
            _ = try Self.metadata(original.url, fd: original.fd, directory: true, node: before, install: false)
            try verifyFiles(in: original, url: original.url, expected: expected, records: records,
                limits: limits, rehash: false, opaqueArchive: opaqueArchive, check: check)
            guard ["vault-verified-", "checked-vault-ready-", "checked-evidence-ready-"].contains(destinationPrefix) else { throw Failure.unsupported }
            let destination = destinationPrefix + UUID().uuidString
            try check()
            try authority.requireCurrent(); try original.requireBinding(expected: before)
            _ = try Self.metadata(original.url, fd: original.fd, directory: true, node: before, install: false)
            try verifyFiles(in: original, url: original.url, expected: expected, records: records,
                limits: limits, rehash: false, opaqueArchive: opaqueArchive, check: {})
            try original.requireBinding(expected: before)
            try Self.requireAbsent(parent, destination)
            // No arbitrary callback between final admission and exclusive move.
            let moved = originalName.withCString { from in destination.withCString { to in
                renameatx_np(parent.fd, from, parent.fd, to, UInt32(RENAME_EXCL))
            }}
            guard moved == 0 else { throw Failure.occupied }
            adoptionInDoubt = true
            let url = parent.url.appendingPathComponent(destination, isDirectory: true)
            func movedStamp() throws -> Stamp {
                try authority.requireCurrent()
                try Self.requireAbsent(parent, originalName)
                let stamp = try Self.observed(url, fd: original.fd, directory: true, node: before)
                var entry = stat()
                guard destination.withCString({ fstatat(parent.fd, $0, &entry, AT_SYMLINK_NOFOLLOW) }) == 0,
                      Stamp(entry, directory: true) == stamp,
                      stamp.sameNode(before), stamp.mode == before.mode, stamp.links == before.links,
                      stamp.bytes == before.bytes, stamp.msec == before.msec, stamp.mnano == before.mnano
                else { throw Failure.changed }
                return stamp
            }
            let after = try movedStamp()
            _ = try Self.metadata(url, fd: original.fd, directory: true, node: before, install: false)
            try verifyFiles(in: original, url: url, expected: expected, records: records,
                limits: limits, rehash: true, opaqueArchive: opaqueArchive, check: check)
            try check()
            // All arbitrary check callbacks precede this exact terminal proof.
            guard try movedStamp() == after else { throw Failure.changed }
            try verifyFiles(in: original, url: url, expected: expected, records: records,
                limits: limits, rehash: false, opaqueArchive: opaqueArchive, check: {})
            guard try movedStamp() == after else { throw Failure.changed }
            _ = try Self.metadata(url, fd: original.fd, directory: true, node: before, install: false)
            guard try movedStamp() == after else { throw Failure.changed }
            let duplicate = dup(original.fd)
            guard duplicate >= 0 else { throw Failure.changed }
            let published = try Directory(url, admittedFD: duplicate)
            guard published.initial == after else { throw Failure.changed }
            current = published; currentName = destination; ownedRootStamp = after
            adoptionInDoubt = false
            return published
            #else
            throw Failure.protectionUnavailable
            #endif
        }

        func verifyCurrent(records: [LogicalRecord], expected: [String: Stamp], limits: Limits,
                           rehash: Bool = false, opaqueArchive: Bool = false,
                           cancellation: CheckedExportCancellation? = nil) throws {
            func trustedCheck() throws {
                try BackupVaultNormalization.terminalCheck()
                try cancellation?.check()
            }
            try trustedCheck()
            try authority.requireCurrent(); try current.requireBinding(expected: ownedRootStamp)
            if currentName != originalName { try Self.requireAbsent(parent, originalName) }
            _ = try Self.metadata(current.url, fd: current.fd, directory: true, node: current.initial, install: false)
            try verifyFiles(in: current, url: current.url, expected: expected, records: records,
                limits: limits, rehash: rehash, opaqueArchive: opaqueArchive, check: trustedCheck)
            guard try current.exactNames(records.map(\.name), limit: limits.files) else { throw Failure.changed }
            for (name, stamp) in expected {
                guard try current.entry(name) == stamp else { throw Failure.changed }
            }
            _ = try Self.metadata(current.url, fd: current.fd, directory: true, node: current.initial, install: false)
            try current.requireBinding(expected: ownedRootStamp)
            try authority.requireCurrent()
        }

        /// No broad removeItem or prefix cleanup. Retain everything unknown.
        /// If an exclusive rename happened but the new binding/digest was not
        /// proved, never learn cleanup authority from the new pathname.
        @discardableResult
        func cleanupOwnedPartial() -> Bool {
            guard !adoptionInDoubt else { return false }
            do {
                try authority.requireCurrent(); try current.requireBinding(expected: ownedRootStamp)
                guard try current.exactNames(Array(owned.keys), limit: owned.count) else { return false }
                // Preflight all names/stamps before deleting any owned child.
                for (name, stamp) in owned {
                    guard try current.entry(name) == stamp else { return false }
                }
                var remaining = Set(owned.keys)
                for (name, stamp) in owned {
                    try authority.requireCurrent(); try current.requireBinding(expected: ownedRootStamp)
                    let fd = name.withCString { openat(current.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
                    guard fd >= 0 else { return false }
                    defer { close(fd) }
                    var info = stat()
                    guard fstat(fd, &info) == 0, Stamp(info, directory: false) == stamp,
                          try current.entry(name) == stamp,
                          name.withCString({ unlinkat(current.fd, $0, 0) }) == 0,
                          fstat(fd, &info) == 0,
                          UInt64(truncatingIfNeeded: info.st_dev) == stamp.device,
                          UInt64(truncatingIfNeeded: info.st_ino) == stamp.inode,
                          info.st_nlink == 0 else { return false }
                    try Self.requireAbsent(current, name)
                    remaining.remove(name)
                    guard try current.exactNames(Array(remaining), limit: remaining.count) else { return false }
                    ownedRootStamp = try current.current()
                }
                try authority.requireCurrent(); try current.requireBinding(expected: ownedRootStamp)
                guard try current.names(limit: 1).isEmpty,
                      currentName.withCString({ unlinkat(parent.fd, $0, AT_REMOVEDIR) }) == 0 else { return false }
                var held = stat()
                guard fstat(current.fd, &held) == 0,
                      UInt64(truncatingIfNeeded: held.st_dev) == current.initial.device,
                      UInt64(truncatingIfNeeded: held.st_ino) == current.initial.inode,
                      held.st_nlink == 0 else { return false }
                try Self.requireAbsent(parent, currentName)
                return true
            } catch { return false /* unknown derived evidence is retained */ }
        }
    }


    /// Concrete cancellation owned by the explicit checked-export action.
    /// No user-supplied Progress subclass or external check callback enters
    /// the native stage/creator terminal proof.
    final class CheckedExportCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock(); cancelled = true; lock.unlock()
        }
        func check() throws {
            lock.lock(); let stop = cancelled; lock.unlock()
            if stop || Task<Never, Never>.isCancelled { throw CancellationError() }
        }
    }

    /// Revocable synchronous held-FD source. No pathname or descriptor is
    /// exposed to ZIPFoundation or the caller, and a retained provider can
    /// no longer read after its operation closes.
    final class CheckedVaultReader {
        private var input: FileHandle?
        private let directory: Directory, name: String, stamp: Stamp
        private let owner = pthread_self()
        private let cancellation: CheckedExportCancellation

        fileprivate init(input: FileHandle, directory: Directory, name: String, stamp: Stamp,
                         cancellation: CheckedExportCancellation) {
            self.input = input; self.directory = directory; self.name = name; self.stamp = stamp
            self.cancellation = cancellation
        }

        fileprivate func revoke() {
            guard pthread_equal(owner, pthread_self()) != 0 else { return }
            let original = input; input = nil
            try? original?.close()
        }

        func read(position: Int64, count: Int) throws -> Data {
            guard pthread_equal(owner, pthread_self()) != 0, let input, position >= 0,
                  count >= 0, count <= 256 * 1024, position <= stamp.bytes,
                  Int64(count) <= stamp.bytes - position else { throw Failure.changed }
            try cancellation.check()
            var info = stat()
            guard fstat(input.fileDescriptor, &info) == 0, Stamp(info, directory: false) == stamp,
                  try directory.entry(name) == stamp else { throw Failure.changed }
            try input.seek(toOffset: UInt64(position))
            var output = Data()
            while output.count < count {
                try cancellation.check()
                let size = count - output.count
                guard let data = try input.read(upToCount: size), !data.isEmpty, data.count <= size
                else { throw Failure.corrupt }
                output.append(data)
            }
            try cancellation.check()
            guard fstat(input.fileDescriptor, &info) == 0, Stamp(info, directory: false) == stamp,
                  try directory.entry(name) == stamp else { throw Failure.changed }
            return output
        }
    }

    final class CheckedVaultReadAccess {
        let records: [LogicalRecord]
        private let directory: Directory, native: NativeStage, stamps: [String: Stamp]
        private let byName: [Data: LogicalRecord]
        private let owner = pthread_self()
        private let cancellation: CheckedExportCancellation
        private var active = true

        fileprivate init(records: [LogicalRecord], directory: Directory, native: NativeStage,
                         stamps: [String: Stamp], cancellation: CheckedExportCancellation) {
            self.records = records; self.directory = directory; self.native = native
            self.byName = Dictionary(uniqueKeysWithValues: records.map { (Data($0.name.utf8), $0) })
            self.stamps = stamps; self.cancellation = cancellation
        }

        fileprivate func revoke() { active = false }

        func withReader<Value>(name: String, _ body: (CheckedVaultReader) throws -> Value) throws -> Value {
            guard pthread_equal(owner, pthread_self()) != 0, active,
                  let record = byName[Data(name.utf8)],
                  let stamp = stamps[record.name], stamp.bytes == record.bytes else { throw Failure.changed }
            try cancellation.check()
            let fd = name.withCString { openat(directory.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard fd >= 0 else { throw Failure.changed }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, Stamp(info, directory: false) == stamp,
                  try directory.entry(name) == stamp else { try? input.close(); throw Failure.changed }
            do { try native.verifyCreator(name: name, fd: fd, expected: stamp) }
            catch { try? input.close(); throw error }
            let session = CheckedVaultReader(input: input, directory: directory, name: name,
                stamp: stamp, cancellation: cancellation)
            defer { session.revoke() }
            let result = try body(session)
            try cancellation.check()
            guard fstat(fd, &info) == 0, Stamp(info, directory: false) == stamp,
                  try directory.entry(name) == stamp else { throw Failure.changed }
            return result
        }
    }

    // A physical ordinary member never inherits its logical archive path.
    // The owner reserves a flat unique creator and exposes only a bounded,
    // revocable byte sink/source. This does not establish a recursive capture
    // census, SQLite destination authority, or an active backup route.
    private final class CheckedOrdinarySink {
        private let native: NativeStage
        private let creator: FileHandle
        private let name: String
        private let cancellation: CheckedExportCancellation
        private let maximum: Int64
        private let owner = pthread_self()
        private var stamp: Stamp
        private var written: Int64 = 0
        private var active = true
        private var sealed: BackupOrdinaryByteCopy.Fingerprint?

        private init(native: NativeStage, creator: FileHandle, name: String, stamp: Stamp,
                     maximum: Int64, cancellation: CheckedExportCancellation) {
            self.native = native; self.creator = creator; self.name = name
            self.stamp = stamp; self.maximum = maximum; self.cancellation = cancellation
        }

        static func reserve(parent: Directory, maximum: Int64,
                            cancellation: CheckedExportCancellation) throws -> CheckedOrdinarySink {
            guard maximum >= 0, maximum <= Int64(StrapBackup.manualZIPMaxEntryBytes)
            else { throw Failure.budget }
            try cancellation.check()
            let authority = try NativeStage.ParentAuthority.admit(parent)
            try authority.requireCurrent()
            let stageName = "checked-ordinary-partial-" + UUID().uuidString
            guard stageName.withCString({ mkdirat(parent.fd, $0, mode_t(0o700)) }) == 0
            else { throw Failure.occupied }
            let fd = stageName.withCString { openat(parent.fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard fd >= 0 else { throw Failure.occupied }
            let root = try Directory(parent.url.appendingPathComponent(stageName, isDirectory: true), admittedFD: fd)
            let native = NativeStage(authority: authority, stage: root, name: stageName)
            var completed = false
            defer { if !completed { _ = native.cleanupOwnedPartial() } }
            try native.protectEmptyRoot()
            try native.requireBeforeCreate()
            let name = "ordinary-member-" + UUID().uuidString
            let output = name.withCString { openat(root.fd, $0,
                O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600)) }
            guard output >= 0 else { throw Failure.occupied }
            let creator = FileHandle(fileDescriptor: output, closeOnDealloc: true)
            var info = stat()
            guard fstat(output, &info) == 0, let born = Stamp(info, directory: false),
                  born.bytes == 0, try root.entry(name) == born else { throw Failure.changed }
            let protected = try native.protectCreator(name: name, fd: output, born: born)
            let result = CheckedOrdinarySink(native: native, creator: creator, name: name,
                stamp: protected, maximum: maximum, cancellation: cancellation)
            try result.requireCreator()
            completed = true
            return result
        }

        private func requireCreator() throws {
            guard pthread_equal(owner, pthread_self()) != 0 else { throw Failure.changed }
            try native.verifyCreator(name: name, fd: creator.fileDescriptor, expected: stamp)
        }

        func write(_ data: Data) throws {
            guard pthread_equal(owner, pthread_self()) != 0 else { throw Failure.changed }
            do {
                guard active, sealed == nil,
                      !data.isEmpty, data.count <= BackupOrdinaryByteCopy.chunkBytes,
                      Int64(data.count) <= maximum - written else { throw Failure.budget }
                try cancellation.check()
                try requireCreator()
                guard let free = ChunkedBackupRepository.freeBytes(native.original.url),
                      free > ChunkedBackupRepository.defaultReserveBytes,
                      Int64(data.count) <= free - ChunkedBackupRepository.defaultReserveBytes
                else { throw Failure.capacity }
                try requireCreator()
                try creator.write(contentsOf: data)
                written += Int64(data.count)
                var info = stat()
                guard fstat(creator.fileDescriptor, &info) == 0,
                      let observed = Stamp(info, directory: false), observed.sameNode(stamp),
                      observed.mode == stamp.mode, observed.links == stamp.links, observed.bytes == written,
                      try native.original.entry(name) == observed else { throw Failure.changed }
                try native.advanceCreator(name: name, previous: stamp, written: observed)
                stamp = observed
                try requireCreator()
                try cancellation.check()
            } catch {
                active = false
                throw error
            }
        }

        private func hashHeld(expected: BackupOrdinaryByteCopy.Fingerprint) throws {
            try cancellation.check()
            try requireCreator()
            guard expected.bytes == written, stamp.bytes == written else { throw Failure.changed }
            try creator.seek(toOffset: 0)
            let observed = try BackupOrdinaryByteCopy.stream(expectedBytes: expected.bytes,
                maximumBytes: maximum, expectedSHA256: expected.sha256, read: { count in
                    try self.requireCreator()
                    let data = try self.creator.read(upToCount: count) ?? Data()
                    try self.requireCreator()
                    return data
                }, consume: { _ in }, check: cancellation.check)
            guard observed == expected else { throw Failure.changed }
            try requireCreator()
            try cancellation.check()
        }

        func seal(expected: BackupOrdinaryByteCopy.Fingerprint) throws {
            guard pthread_equal(owner, pthread_self()) != 0, active, sealed == nil
            else { throw Failure.changed }
            active = false // never reopen for writing after the sealing attempt
            try cancellation.check()
            try requireCreator()
            try creator.synchronize()
            try hashHeld(expected: expected)
            sealed = expected
        }

        func withReader<Value>(_ body: (CheckedVaultReader) throws -> Value) throws -> Value {
            guard pthread_equal(owner, pthread_self()) != 0, !active, sealed != nil
            else { throw Failure.changed }
            try cancellation.check()
            try requireCreator()
            let fd = name.withCString { openat(native.original.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard fd >= 0 else { throw Failure.changed }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do { try native.verifyCreator(name: name, fd: fd, expected: stamp) }
            catch { try? input.close(); throw error }
            let reader = CheckedVaultReader(input: input, directory: native.original,
                name: name, stamp: stamp, cancellation: cancellation)
            defer { reader.revoke() }
            let result = try body(reader)
            try cancellation.check()
            try requireCreator()
            try native.verifyCreator(name: name, fd: fd, expected: stamp)
            return result
        }

        func requireVerified() throws {
            guard let sealed else { throw Failure.changed }
            try hashHeld(expected: sealed)
        }

        #if DEBUG
        func mutateOwnSealedCreatorForTest() throws {
            guard sealed != nil else { throw Failure.changed }
            try requireCreator()
            try creator.seek(toOffset: 0)
            try creator.write(contentsOf: Data([0xff]))
            try creator.synchronize()
            // Deliberate unknown derived bytes are never enrolled.
        }
        #endif

        @discardableResult
        func cleanup() -> Bool {
            guard pthread_equal(owner, pthread_self()) != 0 else { return false }
            active = false
            sealed = nil
            return native.cleanupOwnedPartial()
        }
    }

    // Application-owned stored ZIP32 transport. Local/central/EOCD field
    // layout comes from the earlier independently reviewed DatedPortableZIP32
    // writer, but this independent logical archive streams raw members
    // instead of retaining portable chunk bodies or receipt authority.
    private struct CheckedStoredZIP32 {
        struct Member {
            let path: String
            let bytes: UInt64
            let crc32: UInt32
            let sha256: String
            let offset: UInt64
        }
        static let marker = "strap-checked-evidence-export-v1.json"
        static let markerData = Data("{\"type\":\"strap-checked-evidence-export-v1\",\"restoreEnabled\":false}".utf8)
        static let maximum = PortableChunkedBackup.maximumPhysicalZIPBytes
        static let maximumMembers = 4096
        static let maximumNameBytes = 1024
        static let pieceBytes = 256 * 1024

        static func admissible(_ path: String) throws -> Bool {
            guard path.utf8.count <= maximumNameBytes,
                  Data(path.utf8) == Data(path.precomposedStringWithCanonicalMapping.utf8),
                  !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return false }
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.isEmpty, components.count <= 18,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
            if [marker, "manifest.json", "persisted-records.plist",
                "strap-history-v18.json", "Strap/gps-runs-v2.json"].contains(path) { return true }
            if path.hasPrefix("captures/") {
                return components.count >= 2 && StrapBackup.allowedPath(path)
            }
            guard path.hasPrefix("sleep-recovery/"),
                  path.utf8.allSatisfy({ (33...126).contains($0) }) else { return false }
            let raw = String(path.dropFirst("sleep-recovery/".count))
            let leaf = try BackupVaultNormalization.leaf(raw)
            return !leaf.compressed && leaf.claimedDigest != nil && leaf.source == raw
        }

        struct PathMap {
            private var files = [Data: Data](), directories = [Data: Data]()
            private var work = 0
            mutating func admit(_ path: String) throws {
                guard try CheckedStoredZIP32.admissible(path) else { throw Failure.unsupported }
                let full = Data(path.utf8)
                let folded = BackupVaultNormalization.checkedAliasKey(path)
                guard files[folded] == nil, directories[folded] == nil else { throw Failure.corrupt }
                let components = path.split(separator: "/")
                if components.count > 1 {
                    for n in 1..<components.count {
                        let ancestor = components.prefix(n).joined(separator: "/")
                        let raw = Data(ancestor.utf8), key = BackupVaultNormalization.checkedAliasKey(ancestor)
                        guard files[key] == nil, directories[key] == nil || directories[key] == raw,
                              raw.count + key.count <= 8 * 1024 * 1024 - work else { throw Failure.corrupt }
                        work += raw.count + key.count
                        directories[key] = raw
                    }
                }
                guard full.count + folded.count <= 8 * 1024 * 1024 - work else { throw Failure.budget }
                work += full.count + folded.count
                files[folded] = full
            }
        }

        static func add16(_ x: UInt16, to data: inout Data) {
            data.append(UInt8(truncatingIfNeeded: x)); data.append(UInt8(truncatingIfNeeded: x >> 8))
        }
        static func add32(_ x: UInt32, to data: inout Data) {
            add16(UInt16(truncatingIfNeeded: x), to: &data)
            add16(UInt16(truncatingIfNeeded: x >> 16), to: &data)
        }

        static func localHeader(_ member: Member) -> Data {
            var d = Data()
            add32(0x04034b50, to: &d); add16(20, to: &d); add16(0x0800, to: &d); add16(0, to: &d)
            add16(0, to: &d); add16(0x0021, to: &d)
            add32(member.crc32, to: &d); add32(UInt32(member.bytes), to: &d); add32(UInt32(member.bytes), to: &d)
            add16(UInt16(member.path.utf8.count), to: &d); add16(0, to: &d)
            d.append(contentsOf: member.path.utf8)
            return d
        }

        static func centralHeader(_ member: Member) -> Data {
            var d = Data()
            add32(0x02014b50, to: &d); add16(0x0314, to: &d); add16(20, to: &d)
            add16(0x0800, to: &d); add16(0, to: &d); add16(0, to: &d); add16(0x0021, to: &d)
            add32(member.crc32, to: &d); add32(UInt32(member.bytes), to: &d); add32(UInt32(member.bytes), to: &d)
            add16(UInt16(member.path.utf8.count), to: &d); add16(0, to: &d); add16(0, to: &d)
            add16(0, to: &d); add16(0, to: &d)
            add32(UInt32(0o100600) << 16, to: &d); add32(UInt32(member.offset), to: &d)
            d.append(contentsOf: member.path.utf8)
            return d
        }
        static func endRecord(count: Int, centralBytes: UInt64, centralOffset: UInt64) -> Data {
            var d = Data()
            add32(0x06054b50, to: &d); add16(0, to: &d); add16(0, to: &d)
            add16(UInt16(count), to: &d); add16(UInt16(count), to: &d)
            add32(UInt32(centralBytes), to: &d); add32(UInt32(centralOffset), to: &d)
            add16(0, to: &d)
            return d
        }

        static func updateCRC(_ data: Data, _ crc: uLong) -> uLong {
            data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                zlib.crc32(crc, p.bindMemory(to: UInt8.self).baseAddress, uInt(data.count))
            }
        }

        static func fingerprint(bytes: UInt64, readAt: (UInt64, Int) throws -> Data,
                                check: () throws -> Void, consume: (Data) throws -> Void = { _ in })
            throws -> (UInt32, String) {
            guard bytes <= StrapBackup.manualZIPMaxEntryBytes else { throw Failure.budget }
            var offset: UInt64 = 0, crc: uLong = 0, hash = SHA256()
            while offset < bytes {
                try check()
                let count = Int(min(UInt64(pieceBytes), bytes - offset))
                try autoreleasepool {
                    let data = try readAt(offset, count)
                    guard data.count == count else { throw Failure.changed }
                    hash.update(data: data); crc = updateCRC(data, crc)
                    try consume(data)
                }
                offset += UInt64(count)
            }
            try check()
            return (UInt32(truncatingIfNeeded: crc), BackupVaultNormalization.hex(hash.finalize()))
        }

        // Strict decoded-key grammar before Codable. JSONDecoder alone
        // accepts unknown keys and can resolve duplicate object members
        // ambiguously. Checked transport uses the exact existing manifest
        // field schema, explicit nullable optionals, and bounded arrays/maps.
        private indirect enum JSONShape {
            case object(required: [String: JSONShape], optional: [String: JSONShape])
            case dictionary(value: JSONShape, limit: Int)
            case array(JSONShape, limit: Int)
            case nullable(JSONShape)
            case string, integer, null
        }

        private struct StrictJSON {
            let data: Data
            var cursor: Int
            private var tokens = 0
            init(_ data: Data) { self.data = data; cursor = data.startIndex }
            private var next: UInt8? { cursor < data.endIndex ? data[cursor] : nil }

            private mutating func whitespace() {
                while let byte = next, byte == 32 || byte == 9 || byte == 10 || byte == 13 { cursor += 1 }
            }
            private mutating func take(_ byte: UInt8) throws {
                whitespace()
                guard next == byte else { throw Failure.corrupt }
                cursor += 1
            }
            private mutating func literal(_ bytes: [UInt8]) throws {
                whitespace()
                for byte in bytes { guard next == byte else { throw Failure.corrupt }; cursor += 1 }
            }
            private mutating func account(_ check: () throws -> Void) throws {
                try check()
                guard tokens < 1_000_000 else { throw Failure.budget }
                tokens += 1
            }

            private mutating func string(key: Bool, check: () throws -> Void) throws -> String? {
                try account(check)
                whitespace()
                let start = cursor
                try take(34)
                let limit = key ? 4096 : 1024 * 1024
                var lastPoll = cursor
                while let byte = next {
                    guard cursor - start <= limit else { throw Failure.budget }
                    if cursor - lastPoll >= 4096 {
                        try check()
                        lastPoll = cursor
                    }
                    cursor += 1
                    if byte == 34 {
                        if key {
                            let decoded = try JSONDecoder().decode(String.self, from: data.subdata(in: start..<cursor))
                            guard decoded.utf8.count <= 1024,
                                  !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                            else { throw Failure.corrupt }
                            return decoded
                        }
                        return nil
                    }
                    guard byte >= 0x20 else { throw Failure.corrupt }
                    if byte == 92 {
                        guard let escape = next else { throw Failure.corrupt }
                        cursor += 1
                        if escape == 117 {
                            for _ in 0..<4 {
                                guard let h = next, (48...57).contains(h) || (65...70).contains(h) || (97...102).contains(h)
                                else { throw Failure.corrupt }
                                cursor += 1
                            }
                        } else {
                            let allowed: [UInt8] = [34, 92, 47, 98, 102, 110, 114, 116]
                            guard allowed.contains(escape)
                            else { throw Failure.corrupt }
                        }
                    }
                }
                throw Failure.corrupt
            }

            private mutating func integer() throws {
                whitespace()
                if next == 45 { cursor += 1 }
                guard let first = next else { throw Failure.corrupt }
                if first == 48 { cursor += 1 }
                else {
                    guard (49...57).contains(first) else { throw Failure.corrupt }
                    cursor += 1
                    var digits = 1
                    while let byte = next, (48...57).contains(byte) {
                        guard digits < 20 else { throw Failure.budget }
                        digits += 1; cursor += 1
                    }
                }
            }

            mutating func parse(_ shape: JSONShape, depth: Int, check: () throws -> Void) throws {
                guard depth <= 32 else { throw Failure.budget }
                try account(check)
                whitespace()
                switch shape {
                case .string:
                    _ = try string(key: false, check: check)
                case .integer:
                    try integer()
                case .null:
                    try literal([110, 117, 108, 108])
                case let .nullable(item):
                    if next == 110 { try literal([110, 117, 108, 108]) }
                    else { try parse(item, depth: depth + 1, check: check) }
                case let .array(item, limit):
                    try take(91)
                    whitespace()
                    if next == 93 { cursor += 1; return }
                    var count = 0
                    while true {
                        guard count < limit else { throw Failure.budget }
                        try parse(item, depth: depth + 1, check: check)
                        count += 1; whitespace()
                        if next == 93 { cursor += 1; return }
                        try take(44)
                    }
                case let .dictionary(value, limit):
                    try take(123)
                    whitespace()
                    if next == 125 { cursor += 1; return }
                    var seen = Set<Data>()
                    while true {
                        guard seen.count < limit, let key = try string(key: true, check: check),
                              seen.insert(Data(key.precomposedStringWithCanonicalMapping.utf8)).inserted
                        else { throw Failure.corrupt }
                        try take(58)
                        try parse(value, depth: depth + 1, check: check)
                        whitespace()
                        if next == 125 { cursor += 1; return }
                        try take(44)
                    }
                case let .object(required, optional):
                    try take(123)
                    whitespace()
                    var seen = Set<Data>()
                    if next != 125 {
                        while true {
                            guard let key = try string(key: true, check: check),
                                  seen.insert(Data(key.utf8)).inserted,
                                  let item = required[key] ?? optional[key] else { throw Failure.corrupt }
                            try take(58)
                            try parse(item, depth: depth + 1, check: check)
                            whitespace()
                            if next == 125 { break }
                            try take(44)
                        }
                    }
                    try take(125)
                    guard required.keys.allSatisfy({ seen.contains(Data($0.utf8)) }) else { throw Failure.corrupt }
                }
            }

            mutating func finish() throws {
                whitespace()
                guard cursor == data.endIndex else { throw Failure.corrupt }
            }
        }

        #if DEBUG
        static func testEscapedStringCancellationThreshold() throws {
            // Six-byte JSON escape steps can skip every exact modulo-4096
            // cursor in the old polling loop. Cancel on the first additional
            // consumed-byte poll, after the two normal token admissions.
            let escaped = Data(("\"" + String(repeating: #"\u0061"#, count: 2000) + "\"").utf8)
            var scanner = StrictJSON(escaped), observations = 0
            try scanner.parse(.string, depth: 0, check: {
                observations += 1
                if observations == 3 { throw CancellationError() }
            })
            try scanner.finish()
            throw Failure.corrupt // no threshold poll occurred
        }
        #endif

        private static var manifestShape: JSONShape {
            let file: JSONShape = .object(required: ["path": .string, "bytes": .integer, "sha256": .string],
                optional: [:])
            let inventory: JSONShape = .object(required: ["key": .string, "decoding": .string,
                "counts": .dictionary(value: .integer, limit: maximumMembers),
                "sleepAlgorithmVersions": .array(.integer, limit: maximumMembers)],
                optional: ["oldestUnix": .nullable(.integer), "latestUnix": .nullable(.integer)])
            let database: JSONShape = .object(required: ["schema": .array(.string, limit: maximumMembers),
                "rows": .integer], optional: ["oldestUnix": .nullable(.integer), "latestUnix": .nullable(.integer),
                "liveRRRecords": .nullable(.integer), "liveRROldestUnix": .nullable(.integer),
                "liveRRLatestUnix": .nullable(.integer)])
            let identity: JSONShape = .object(required: ["version": .integer, "algorithm": .string, "hashPrefix": .string],
                optional: ["bandIdHash": .nullable(.string), "bandIdSource": .nullable(.string),
                "appVersion": .nullable(.string), "appBuild": .nullable(.string),
                "checkpointDeviceIdentifierHash": .nullable(.string), "checkpointFirmwareRevision": .nullable(.string)])
            return .object(required: ["formatVersion": .integer, "purpose": .string, "createdAt": .string,
                "bundleIdentifier": .string, "build": .string, "algorithmVersion": .integer,
                "files": .array(file, limit: maximumMembers), "persistedRecords": .array(inventory, limit: maximumMembers),
                "missing": .array(.string, limit: maximumMembers), "note": .string],
                optional: ["database": .nullable(database), "deviceIdentity": .nullable(identity),
                "scopedDiagnostic": .null, "diagnosticBuild": .null])
        }

        private static func validateManifest(_ data: Data, members: [Member],
                                             check: () throws -> Void) throws {
            guard data.count <= PortableChunkedBackup.maximumManifestBytes else { throw Failure.budget }
            var scanner = StrictJSON(data)
            try scanner.parse(manifestShape, depth: 0, check: check)
            try scanner.finish()
            try check()
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let actual = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: data)
            guard actual.formatVersion == 1, actual.purpose == "strap-checked-evidence-export-v1",
                  actual.scopedDiagnostic == nil, actual.files.count == members.count - 1,
                  actual.files.count <= maximumMembers else { throw Failure.corrupt }
            var expected = [Data: Member]()
            for member in members where member.path != "manifest.json" {
                guard expected.updateValue(member, forKey: Data(member.path.utf8)) == nil
                else { throw Failure.corrupt }
            }
            for row in actual.files {
                guard let member = expected.removeValue(forKey: Data(row.path.utf8)),
                      row.bytes >= 0, UInt64(row.bytes) == member.bytes,
                      row.sha256 == member.sha256 else { throw Failure.corrupt }
            }
            guard expected.isEmpty else { throw Failure.corrupt }
        }

        // Independent canonical parser reads actual emitted bytes, never
        // extracts a path, and never grants creator/receipt authority.
        static func verify(members: [Member], physicalBytes: UInt64,
                           check: () throws -> Void, readAt: (UInt64, Int) throws -> Data) throws {
            guard physicalBytes >= 22, physicalBytes <= maximum,
                  members.count > 2, members.count <= maximumMembers,
                  members.first?.path == marker, members.last?.path == "manifest.json"
            else { throw Failure.corrupt }
            func read(_ offset: UInt64, _ count: Int) throws -> Data {
                try check()
                guard count >= 0, count <= pieceBytes, offset <= physicalBytes,
                      UInt64(count) <= physicalBytes - offset else { throw Failure.corrupt }
                let data = try readAt(offset, count)
                guard data.count == count else { throw Failure.corrupt }
                return data
            }
            func u16(_ data: Data, _ offset: Int) -> UInt16 {
                let i = data.startIndex + offset
                return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
            }
            func u32(_ data: Data, _ offset: Int) -> UInt32 {
                UInt32(u16(data, offset)) | (UInt32(u16(data, offset + 2)) << 16)
            }
            let trailer = physicalBytes - 22, end = try read(trailer, 22)
            let count = Int(u16(end, 10)), centralStart = UInt64(u32(end, 16)), centralSize = UInt64(u32(end, 12))
            guard u32(end, 0) == 0x06054b50, u16(end, 4) == 0, u16(end, 6) == 0,
                  Int(u16(end, 8)) == count, count == members.count, u16(end, 20) == 0,
                  centralStart <= trailer, centralSize == trailer - centralStart
            else { throw Failure.corrupt }
            var central = centralStart, local: UInt64 = 0, seen = Set<Data>()
            var pathMap = PathMap(), manifest = Data()
            for expected in members {
                try check()
                try pathMap.admit(expected.path)
                guard central <= trailer, 46 <= trailer - central,
                      local <= centralStart else { throw Failure.corrupt }
                let c = try read(central, 46)
                let n = Int(u16(c, 28)), bytes = UInt64(u32(c, 24)), crc = u32(c, 16)
                guard u32(c, 0) == 0x02014b50, u16(c, 4) == 0x0314, u16(c, 6) == 20,
                      u16(c, 8) == 0x0800, u16(c, 10) == 0, u16(c, 12) == 0, u16(c, 14) == 0x0021,
                      u32(c, 20) == u32(c, 24), bytes == expected.bytes, crc == expected.crc32,
                      n > 0, n <= maximumNameBytes, UInt64(n) <= trailer - central - 46,
                      u16(c, 30) == 0, u16(c, 32) == 0, u16(c, 34) == 0, u16(c, 36) == 0,
                      u32(c, 38) == (UInt32(0o100600) << 16), UInt64(u32(c, 42)) == local,
                      expected.offset == local, 30 + UInt64(n) <= centralStart - local,
                      bytes <= centralStart - local - 30 - UInt64(n)
                else { throw Failure.corrupt }
                let name = try read(central + 46, n)
                guard name == Data(expected.path.utf8), seen.insert(name).inserted else { throw Failure.corrupt }
                let l = try read(local, 30)
                guard u32(l, 0) == 0x04034b50, u16(l, 4) == 20, u16(l, 6) == 0x0800,
                      u16(l, 8) == 0, u16(l, 10) == 0, u16(l, 12) == 0x0021,
                      u32(l, 14) == crc, UInt64(u32(l, 18)) == bytes, UInt64(u32(l, 22)) == bytes,
                      Int(u16(l, 26)) == n, u16(l, 28) == 0,
                      try read(local + 30, n) == name else { throw Failure.corrupt }
                let bodyOffset = local + 30 + UInt64(n)
                if expected.path == "manifest.json" {
                    guard bytes <= UInt64(PortableChunkedBackup.maximumManifestBytes) else { throw Failure.budget }
                    try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
                }
                if expected.path.hasPrefix("sleep-recovery/") {
                    let raw = String(expected.path.dropFirst("sleep-recovery/".count))
                    guard try BackupVaultNormalization.leaf(raw).claimedDigest == expected.sha256
                    else { throw Failure.corrupt }
                }
                let found = try fingerprint(bytes: bytes,
                    readAt: { try read(bodyOffset + $0, $1) }, check: check,
                    consume: { piece in
                        if expected.path == "manifest.json" { manifest.append(piece) }
                    })
                guard found.0 == crc, found.1 == expected.sha256 else { throw Failure.corrupt }
                if expected.path == marker {
                    guard bytes == UInt64(markerData.count),
                          try read(bodyOffset, markerData.count) == markerData else { throw Failure.corrupt }
                }
                local = bodyOffset + bytes; central += 46 + UInt64(n)
            }
            guard local == centralStart, central == trailer, seen.count == count,
                  !manifest.isEmpty else { throw Failure.corrupt }
            try check()
            try validateManifest(manifest, members: members, check: check)
            try check()
        }
    }

    private final class CheckedArchiveWriter {
        private static let name = "checked-data.zip"
        static let marker = CheckedStoredZIP32.marker
        static let maximumMembers = CheckedStoredZIP32.maximumMembers
        private static let maximum = Int64(CheckedStoredZIP32.maximum)
        private let native: NativeStage
        private let creator: FileHandle
        private let cancellation: CheckedExportCancellation
        private let owner = pthread_self()
        private var stamp: Stamp
        private var members = [CheckedStoredZIP32.Member]()
        private var paths = Set<Data>()
        private var pathMap = CheckedStoredZIP32.PathMap()
        private var logicalTotal: UInt64 = 0, centralBytes: UInt64 = 0
        private var outputHash = SHA256()
        private var active = true
        private var sealedRecord: LogicalRecord?
        private var publicationAttempted = false

        private init(native: NativeStage, creator: FileHandle, stamp: Stamp,
                     cancellation: CheckedExportCancellation) {
            self.native = native; self.creator = creator; self.stamp = stamp
            self.cancellation = cancellation
        }

        static func reserve(parent: Directory, cancellation: CheckedExportCancellation) throws -> CheckedArchiveWriter {
            try cancellation.check()
            let authority = try NativeStage.ParentAuthority.admit(parent)
            try authority.requireCurrent()
            let name = "checked-evidence-partial-" + UUID().uuidString
            guard name.withCString({ mkdirat(parent.fd, $0, mode_t(0o700)) }) == 0 else { throw Failure.occupied }
            let fd = name.withCString { openat(parent.fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard fd >= 0 else { throw Failure.occupied }
            let root = try Directory(parent.url.appendingPathComponent(name, isDirectory: true), admittedFD: fd)
            let native = NativeStage(authority: authority, stage: root, name: name)
            var completed = false
            defer { if !completed { _ = native.cleanupOwnedPartial() } }
            try native.protectEmptyRoot()
            try native.requireBeforeCreate()
            let output = Self.name.withCString { openat(root.fd, $0,
                O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600)) }
            guard output >= 0 else { throw Failure.occupied }
            let creator = FileHandle(fileDescriptor: output, closeOnDealloc: true)
            var info = stat()
            guard fstat(output, &info) == 0, let born = Stamp(info, directory: false),
                  born.bytes == 0, try root.entry(Self.name) == born else { throw Failure.changed }
            let protected = try native.protectCreator(name: Self.name, fd: output, born: born)
            let result = CheckedArchiveWriter(native: native, creator: creator, stamp: protected,
                cancellation: cancellation)
            try result.requireCreator()
            completed = true
            return result
        }

        private func requireCreator() throws {
            guard pthread_equal(owner, pthread_self()) != 0 else { throw Failure.changed }
            try native.verifyCreator(name: Self.name, fd: creator.fileDescriptor, expected: stamp)
        }
        private func requireCapacity(additional: Int64) throws {
            guard additional >= 0, additional <= Self.maximum - stamp.bytes,
                  let free = ChunkedBackupRepository.freeBytes(native.original.url),
                  free > ChunkedBackupRepository.defaultReserveBytes,
                  additional <= free - ChunkedBackupRepository.defaultReserveBytes
            else { throw Failure.capacity }
        }

        private func emit(_ data: Data) throws {
            try cancellation.check()
            guard !data.isEmpty, data.count <= CheckedStoredZIP32.pieceBytes else { throw Failure.budget }
            try requireCreator()
            try requireCapacity(additional: Int64(data.count))
            try requireCreator()
            try creator.seek(toOffset: UInt64(stamp.bytes))
            try creator.write(contentsOf: data)
            var info = stat()
            guard fstat(creator.fileDescriptor, &info) == 0, let next = Stamp(info, directory: false),
                  next.sameNode(stamp), next.bytes == stamp.bytes + Int64(data.count),
                  next.bytes <= Self.maximum, next.mode == stamp.mode, next.links == stamp.links,
                  try native.original.entry(Self.name) == next else { throw Failure.changed }
            try native.advanceCreator(name: Self.name, previous: stamp, written: next)
            stamp = next
            try requireCreator()
            outputHash.update(data: data)
        }

        private func add(_ record: PersistenceDiagnostics.FileRecord,
                         readAt: (UInt64, Int) throws -> Data) throws {
            guard pthread_equal(owner, pthread_self()) != 0 else { throw Failure.changed }
            do {
                guard active, try CheckedStoredZIP32.admissible(record.path),
                      record.bytes >= 0, UInt64(record.bytes) <= StrapBackup.manualZIPMaxEntryBytes,
                      record.sha256.utf8.count == 64,
                      record.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                      !paths.contains(Data(record.path.utf8)), members.count < Self.maximumMembers,
                      (members.isEmpty ? record.path == Self.marker : record.path != Self.marker),
                      members.last?.path != "manifest.json"
                else { throw Failure.unsupported }
                try pathMap.admit(record.path)
                if record.path.hasPrefix("sleep-recovery/") {
                    let raw = String(record.path.dropFirst("sleep-recovery/".count))
                    guard try BackupVaultNormalization.leaf(raw).claimedDigest == record.sha256
                    else { throw Failure.corrupt }
                }
                let bytes = UInt64(record.bytes), nameBytes = UInt64(record.path.utf8.count)
                guard bytes <= StrapBackup.manualZIPMaxExpandedBytes - logicalTotal else { throw Failure.budget }
                let localBytes = 30 + nameBytes + bytes, newCentral = centralBytes + 46 + nameBytes
                // Exact classic ZIP32 final size including all headers,
                // current local members and eventual central directory.
                let additional = localBytes + newCentral + 22
                guard additional <= UInt64(Self.maximum - stamp.bytes) else { throw Failure.budget }
                try requireCapacity(additional: Int64(additional))
                let first = try CheckedStoredZIP32.fingerprint(bytes: bytes, readAt: readAt, check: cancellation.check)
                guard first.1 == record.sha256 else { throw Failure.changed }
                let member = CheckedStoredZIP32.Member(path: record.path, bytes: bytes, crc32: first.0,
                    sha256: first.1, offset: UInt64(stamp.bytes))
                // Recheck full remaining capacity after first source pass,
                // before the literal original-FD header write.
                try requireCapacity(additional: Int64(additional))
                try emit(CheckedStoredZIP32.localHeader(member))
                let second = try CheckedStoredZIP32.fingerprint(bytes: bytes, readAt: readAt,
                    check: cancellation.check, consume: emit)
                guard second.0 == member.crc32, second.1 == member.sha256 else { throw Failure.changed }
                members.append(member); paths.insert(Data(member.path.utf8))
                logicalTotal += bytes; centralBytes = newCentral
                try cancellation.check()
            } catch { active = false; throw error }
        }

        func addNormalized(_ record: LogicalRecord, from access: CheckedVaultReadAccess) throws {
            guard let bytes = Int(exactly: record.bytes) else { throw Failure.changed }
            let member = PersistenceDiagnostics.FileRecord(path: "sleep-recovery/" + record.name,
                bytes: bytes, sha256: record.sha256)
            try access.withReader(name: record.name) { reader in
                try add(member, readAt: { offset, count in
                    guard let position = Int64(exactly: offset) else { throw Failure.budget }
                    return try reader.read(position: position, count: count)
                })
            }
        }

        func addOrdinary(_ record: PersistenceDiagnostics.FileRecord, from sink: CheckedOrdinarySink) throws {
            let admissible = try CheckedStoredZIP32.admissible(record.path)
            let fixedRole = ["persisted-records.plist", "strap-history-v18.json", "Strap/gps-runs-v2.json"].contains(record.path)
            guard admissible, fixedRole || record.path.hasPrefix("captures/") else { throw Failure.unsupported }
            try sink.withReader { reader in
                try add(record, readAt: { offset, count in
                    guard let position = Int64(exactly: offset) else { throw Failure.budget }
                    return try reader.read(position: position, count: count)
                })
            }
        }

        #if DEBUG
        func addSyntheticMetadata(_ data: Data, path: String) throws {
            guard path == Self.marker || path == "manifest.json",
                  data.count <= PortableChunkedBackup.maximumManifestBytes else { throw Failure.unsupported }
            let member = PersistenceDiagnostics.FileRecord(path: path, bytes: data.count,
                sha256: BackupVaultNormalization.hex(SHA256.hash(data: data)))
            try add(member, readAt: { offset, count in
                try self.cancellation.check()
                guard let start = Int(exactly: offset), start <= data.count, count >= 0,
                      count <= CheckedStoredZIP32.pieceBytes, count <= data.count - start else { throw Failure.changed }
                return data.subdata(in: start..<(start + count))
            })
        }
        #endif

        private func readHeld(_ offset: UInt64, _ count: Int) throws -> Data {
            try cancellation.check()
            try requireCreator()
            guard count >= 0, count <= CheckedStoredZIP32.pieceBytes, offset <= UInt64(stamp.bytes),
                  UInt64(count) <= UInt64(stamp.bytes) - offset else { throw Failure.changed }
            try creator.seek(toOffset: offset)
            var data = Data()
            while data.count < count {
                try cancellation.check()
                let maximum = count - data.count
                guard let piece = try creator.read(upToCount: maximum), !piece.isEmpty,
                      piece.count <= maximum else { throw Failure.changed }
                data.append(piece)
            }
            try requireCreator()
            try cancellation.check()
            return data
        }

        private func hashHeldCreator() throws -> String {
            var count: UInt64 = 0, hash = SHA256()
            while count < UInt64(stamp.bytes) {
                try cancellation.check()
                let size = Int(min(UInt64(CheckedStoredZIP32.pieceBytes), UInt64(stamp.bytes) - count))
                try autoreleasepool { hash.update(data: try readHeld(count, size)) }
                count += UInt64(size)
            }
            try requireCreator()
            try creator.seek(toOffset: count)
            guard (try creator.read(upToCount: 1) ?? Data()).isEmpty else { throw Failure.changed }
            try cancellation.check()
            try requireCreator()
            return BackupVaultNormalization.hex(hash.finalize())
        }

        func seal() throws {
            try cancellation.check()
            guard active, members.count > 2, members.first?.path == Self.marker,
                  members.last?.path == "manifest.json" else { throw Failure.changed }
            active = false
            try StrapBackup.validateManualZIPEntries(members.map(\.bytes))
            let centralOffset = UInt64(stamp.bytes)
            try requireCapacity(additional: Int64(centralBytes + 22))
            for member in members { try emit(CheckedStoredZIP32.centralHeader(member)) }
            try emit(CheckedStoredZIP32.endRecord(count: members.count,
                centralBytes: centralBytes, centralOffset: centralOffset))
            guard UInt64(stamp.bytes) == centralOffset + centralBytes + 22 else { throw Failure.changed }
            try creator.synchronize()
            try requireCreator()
            try CheckedStoredZIP32.verify(members: members, physicalBytes: UInt64(stamp.bytes),
                check: cancellation.check, readAt: readHeld)
            let expected = BackupVaultNormalization.hex(outputHash.finalize())
            let actual = try hashHeldCreator()
            guard actual == expected else { throw Failure.changed }
            sealedRecord = LogicalRecord(name: Self.name, bytes: stamp.bytes, sha256: actual)
        }

        func publish(source: CheckedSourceProof, ordinary: [OrdinarySourceProof] = []) throws -> URL {
            guard let sealedRecord else { throw Failure.changed }
            try cancellation.check()
            for proof in ordinary { try proof.requireCurrent(rehash: true) }
            try source.requireCurrent(cancellation: cancellation)
            try requireCreator()
            publicationAttempted = true
            let final = try native.renameVerified(records: [sealedRecord], expected: [Self.name: stamp],
                limits: .standard, destinationPrefix: "checked-evidence-ready-", opaqueArchive: true,
                check: cancellation.check)
            try cancellation.check()
            try source.requireCurrent(cancellation: cancellation)
            try native.verifyCurrent(records: [sealedRecord], expected: [Self.name: stamp],
                limits: .standard, rehash: true, opaqueArchive: true, cancellation: cancellation)
            try cancellation.check()
            try source.requireCurrent(cancellation: cancellation)
            guard try hashHeldCreator() == sealedRecord.sha256 else { throw Failure.changed }
            try cancellation.check()
            try source.requireCurrent(cancellation: cancellation)
            for proof in ordinary { try proof.requireCurrent() }
            try cancellation.check()
            try requireCreator()
            return final.url.appendingPathComponent(Self.name)
        }

        #if DEBUG
        func mutateOwnCreatorAfterSealForTest() throws {
            guard sealedRecord != nil else { throw Failure.changed }
            try requireCreator()
            try creator.seek(toOffset: 0); try creator.write(contentsOf: Data([0])); try creator.synchronize()
        }
        #endif

        func retainOrCleanupFailedPartial() {
            active = false
            if !publicationAttempted { _ = native.cleanupOwnedPartial() }
        }
    }

    // Bounded read-only complete capture namespace. Directory descriptors
    // stay held; one regular leaf FD at a time avoids unbounded FD retention.
    // Reopening for final hash must match the ORIGINAL captured stamp/name
    // and parent namespace, never learn new authority from current bytes.
    private final class CheckedCaptureCensus {
        private struct Dir {
            let directory: Directory
            let stamp: Stamp
            let names: [String]
        }
        private struct Leaf {
            let parent: Directory
            let parentStamp: Stamp
            let name: String
            let path: String
            let stamp: Stamp
        }
        private static let maximumDirectories = 128
        private static let maximumFiles = 4090
        private static let maximumDepth = 16
        private static let maximumPathWork = 4 * 1024 * 1024
        private let documents: Directory
        private let authority: NativeStage.ParentAuthority
        private let documentsStamp: Stamp
        private let captures: Directory?
        private let dirs: [Dir]
        private let leaves: [Leaf]
        private let cancellation: CheckedExportCancellation

        private static func component(_ name: String) -> Bool {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return false }
            return Data(name.utf8) == Data(name.precomposedStringWithCanonicalMapping.utf8)
        }
        private static func folded(_ path: String) -> Data {
            BackupVaultNormalization.checkedAliasKey(path)
        }
        private static func observeCaptureRoot(_ documents: Directory, stamp: Stamp)
            throws -> (Stamp?, [String]) {
            try documents.requireBinding(expected: stamp)
            let names = try documents.names(limit: Limits.standard.files)
            let aliases = names.filter { folded($0) == folded("captures") }
            var info = stat()
            if fstatat(documents.fd, "captures", &info, AT_SYMLINK_NOFOLLOW) != 0 {
                let failure = errno
                guard failure == ENOENT, aliases.isEmpty else { throw Failure.changed }
                try documents.requireBinding(expected: stamp)
                return (nil, names)
            }
            guard aliases.count == 1, Data(aliases[0].utf8) == Data("captures".utf8),
                  let actual = Stamp(info, directory: true) else { throw Failure.changed }
            try documents.requireBinding(expected: stamp)
            return (actual, names)
        }

        private init(documents: Directory, authority: NativeStage.ParentAuthority,
                     cancellation: CheckedExportCancellation) throws {
            self.documents = documents; self.authority = authority; self.cancellation = cancellation
            try cancellation.check()
            try authority.requireCurrent()
            let docsStamp = try documents.current()
            documentsStamp = docsStamp
            let (rootStamp, _) = try Self.observeCaptureRoot(documents, stamp: docsStamp)
            guard let rootStamp else {
                captures = nil; dirs = []; leaves = []
                return
            }
            let fd = openat(documents.fd, "captures", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw Failure.changed }
            let root = try Directory(documents.url.appendingPathComponent("captures", isDirectory: true), admittedFD: fd)
            guard root.initial == rootStamp else { throw Failure.changed }
            captures = root
            var directoryProofs = [Dir](), members = [Leaf]()
            var pathWork = 0, total: Int64 = 0
            let maximumBytes = Int64(CheckedStoredZIP32.maximum) - 64 * 1024 * 1024
            func visit(_ directory: Directory, prefix: String, depth: Int) throws {
                try cancellation.check()
                guard depth <= Self.maximumDepth, directoryProofs.count < Self.maximumDirectories
                else { throw Failure.budget }
                let stamp = try directory.current()
                let names = try directory.names(limit: Self.maximumFiles + Self.maximumDirectories)
                directoryProofs.append(.init(directory: directory, stamp: stamp, names: names))
                var aliases = Set<Data>()
                for name in names {
                    try cancellation.check()
                    let path = prefix + "/" + name
                    guard Self.component(name), aliases.insert(Self.folded(name)).inserted,
                          path.utf8.count <= CheckedStoredZIP32.maximumNameBytes,
                          path.utf8.count <= Self.maximumPathWork - pathWork
                    else { throw Failure.unsupported }
                    pathWork += path.utf8.count
                    try directory.requireBinding(expected: stamp)
                    var info = stat()
                    guard name.withCString({ fstatat(directory.fd, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0
                    else { throw Failure.changed }
                    let kind = info.st_mode & mode_t(S_IFMT)
                    if kind == mode_t(S_IFDIR) {
                        // Bound retained capture directory descriptors and
                        // depth before opening another actual child FD.
                        guard depth < Self.maximumDepth, directoryProofs.count < Self.maximumDirectories
                        else { throw Failure.budget }
                        guard let admitted = Stamp(info, directory: true) else { throw Failure.changed }
                        let childFD = name.withCString { openat(directory.fd, $0,
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK) }
                        guard childFD >= 0 else { throw Failure.changed }
                        let child = try Directory(directory.url.appendingPathComponent(name, isDirectory: true),
                            admittedFD: childFD)
                        guard child.initial == admitted else { throw Failure.changed }
                        try visit(child, prefix: path, depth: depth + 1)
                    } else {
                        // Unknown, special or unreadable members never become
                        // silent omissions. Preserve or fail closed; no source
                        // ownership is inferred for nested/passive evidence.
                        guard members.count < Self.maximumFiles,
                              let file = Stamp(info, directory: false),
                              StrapBackup.allowedPath(path),
                              file.bytes <= Int64(StrapBackup.manualZIPMaxEntryBytes),
                              file.bytes <= maximumBytes - total else { throw Failure.unsupported }
                        total += file.bytes
                        members.append(.init(parent: directory, parentStamp: stamp,
                            name: name, path: path, stamp: file))
                    }
                }
                guard try directory.exactNames(names, limit: Self.maximumFiles + Self.maximumDirectories)
                else { throw Failure.changed }
                try directory.requireBinding(expected: stamp)
            }
            try visit(root, prefix: "captures", depth: 0)
            dirs = directoryProofs
            leaves = members.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
            try requireCurrent()
        }

        var memberCount: Int { leaves.count }
        var logicalBytes: Int64 { leaves.reduce(0) { $0 + $1.stamp.bytes } }

        static func admitActualDocuments(cancellation: CheckedExportCancellation) throws -> CheckedCaptureCensus {
            guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            else { throw Failure.changed }
            let docs = try Directory(url)
            return try .init(documents: docs, authority: NativeStage.ParentAuthority.admitActualDocuments(docs),
                cancellation: cancellation)
        }

        #if DEBUG
        static func admitSynthetic(documents: URL, cancellation: CheckedExportCancellation) throws -> CheckedCaptureCensus {
            // Before opening anything, this DEBUG fixture must be a strict
            // descendant of the actual app temporary directory, not Support.
            guard documents.isFileURL else { throw Failure.unsupported }
            let temp = FileManager.default.temporaryDirectory.standardizedFileURL
                .resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let candidate = documents.standardizedFileURL.resolvingSymlinksInPath()
                .standardizedFileURL.pathComponents
            guard candidate.count > temp.count, candidate.starts(with: temp) else { throw Failure.unsupported }
            let docs = try Directory(documents)
            return try .init(documents: docs, authority: NativeStage.ParentAuthority.admitSyntheticTemporary(docs),
                cancellation: cancellation)
        }
        #endif

        func requireCurrent() throws {
            try cancellation.check()
            try authority.requireCurrent()
            let (rootStamp, _) = try Self.observeCaptureRoot(documents, stamp: documentsStamp)
            if let captures {
                guard rootStamp == captures.initial else { throw Failure.changed }
            } else {
                guard rootStamp == nil else { throw Failure.changed }
            }
            for observed in dirs {
                try cancellation.check()
                try observed.directory.requireBinding(expected: observed.stamp)
                guard try observed.directory.exactNames(observed.names,
                    limit: Self.maximumFiles + Self.maximumDirectories) else { throw Failure.changed }
                try observed.directory.requireBinding(expected: observed.stamp)
            }
            for leaf in leaves {
                try cancellation.check()
                guard try leaf.parent.entry(leaf.name) == leaf.stamp else { throw Failure.changed }
            }
            // Terminal second directory sweep after the member checks; the
            // future actual caller must still hold its one writer lease.
            // This narrows a sequential race, not cross-resource atomicity.
            for observed in dirs {
                try cancellation.check()
                try observed.directory.requireBinding(expected: observed.stamp)
                guard try observed.directory.exactNames(observed.names,
                    limit: Self.maximumFiles + Self.maximumDirectories) else { throw Failure.changed }
                try observed.directory.requireBinding(expected: observed.stamp)
            }
            let (terminalRoot, _) = try Self.observeCaptureRoot(documents, stamp: documentsStamp)
            guard terminalRoot == rootStamp else { throw Failure.changed }
            try documents.requireBinding(expected: documentsStamp)
            try authority.requireCurrent()
        }

        private func withLeaf<Value>(_ leaf: Leaf,
                                     read: ((Int) throws -> Data) throws -> Value) throws -> Value {
            let fd = leaf.name.withCString { openat(leaf.parent.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard fd >= 0 else { throw Failure.changed }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            func requireOriginal() throws {
                try cancellation.check()
                try authority.requireCurrent()
                try leaf.parent.requireBinding(expected: leaf.parentStamp)
                var info = stat()
                guard fstat(fd, &info) == 0, Stamp(info, directory: false) == leaf.stamp,
                      try leaf.parent.entry(leaf.name) == leaf.stamp else { throw Failure.changed }
            }
            try requireOriginal()
            let result = try read({ count in
                guard count > 0, count <= BackupOrdinaryByteCopy.chunkBytes else { throw Failure.budget }
                try requireOriginal()
                let bytes = try handle.read(upToCount: count) ?? Data()
                try requireOriginal()
                return bytes
            })
            try requireOriginal()
            return result
        }

        // This records actual literal copies, not runtime capture ownership.
        // The real full-backup caller must STILL compare every required top-
        // level capture against its copied protected SQLite metadata/fence.
        func copyToArchive(parent: Directory, output: CheckedArchiveWriter)
            throws -> ([PersistenceDiagnostics.FileRecord], OrdinarySourceProof) {
            try requireCurrent()
            var files = [PersistenceDiagnostics.FileRecord]()
            for leaf in leaves {
                try cancellation.check()
                let sink = try CheckedOrdinarySink.reserve(parent: parent, maximum: leaf.stamp.bytes,
                    cancellation: cancellation)
                var cleanupAttempted = false
                defer { if !cleanupAttempted { _ = sink.cleanup() } }
                let fingerprint = try withLeaf(leaf) { read in
                    try BackupOrdinaryByteCopy.stream(expectedBytes: leaf.stamp.bytes,
                        maximumBytes: leaf.stamp.bytes, read: read, consume: sink.write, check: cancellation.check)
                }
                try sink.seal(expected: fingerprint)
                guard let count = Int(exactly: fingerprint.bytes) else { throw Failure.budget }
                let record = PersistenceDiagnostics.FileRecord(path: leaf.path, bytes: count, sha256: fingerprint.sha256)
                try output.addOrdinary(record, from: sink)
                try sink.requireVerified()
                cleanupAttempted = true
                guard sink.cleanup() else { throw Failure.changed }
                files.append(record)
            }
            try requireCurrent()
            var fingerprints = [Data: PersistenceDiagnostics.FileRecord]()
            for file in files {
                guard fingerprints.updateValue(file, forKey: Data(file.path.utf8)) == nil else { throw Failure.changed }
            }
            let exact = fingerprints
            let proof = OrdinarySourceProof(verify: { rehash in
                try self.requireCurrent()
                if rehash {
                    for leaf in self.leaves {
                        guard let record = exact[Data(leaf.path.utf8)] else { throw Failure.changed }
                        let actual = try self.withLeaf(leaf) { read in
                            try BackupOrdinaryByteCopy.stream(expectedBytes: leaf.stamp.bytes,
                                maximumBytes: leaf.stamp.bytes, expectedSHA256: record.sha256,
                                read: read, consume: { _ in }, check: self.cancellation.check)
                        }
                        guard actual.bytes == Int64(record.bytes), actual.sha256 == record.sha256
                        else { throw Failure.changed }
                    }
                }
                try self.requireCurrent()
            })
            try proof.requireCurrent(rehash: true)
            return (files, proof)
        }
    }

    private struct OrdinarySourceProof {
        // Captures the actual original read descriptor, bound parent and
        // ancestor scope. Never returns a pathname or writer authority.
        let verify: (Bool) throws -> Void
        func requireCurrent(rehash: Bool = false) throws { try verify(rehash) }
    }

    fileprivate struct CheckedSourceProof {
        let root: Directory
        let ancestry: NativeStage.ParentAuthority
        let rootStamp: Stamp
        let names: [String]
        let stamps: [String: Stamp]
        let limit: Int
        func requireCurrent(cancellation: CheckedExportCancellation) throws {
            try cancellation.check()
            try ancestry.requireCurrent()
            try root.requireBinding(expected: rootStamp)
            guard try root.exactNames(names, limit: limit) else { throw Failure.changed }
            for (name, stamp) in stamps {
                try cancellation.check()
                guard try root.entry(name) == stamp else { throw Failure.changed }
            }
            try cancellation.check()
            try root.requireBinding(expected: rootStamp)
            try ancestry.requireCurrent()
        }
    }

    #if DEBUG
    // Fixed-role synthetic characterization only. The actual active caller
    // must prove its real support/Documents ancestry and complete ordinary
    // source inventory. This function cannot read a live SQLite member.
    enum OrdinaryMemberTestRole {
        case legacyHistory, gpsRunIndex
        fileprivate var sourceName: String {
            switch self {
            case .legacyHistory: return "strap-history-v18.json"
            case .gpsRunIndex: return "gps-runs-v2.json"
            }
        }
        fileprivate var logicalPath: String {
            switch self {
            case .legacyHistory: return "strap-history-v18.json"
            case .gpsRunIndex: return "Strap/gps-runs-v2.json"
            }
        }
    }

    enum OrdinaryMemberTestFault { case none, cancelAfterSeal, mutateOwnAfterSeal }

    private static func withProtectedOrdinaryMember(sourceParent: URL, stageParent: URL,
                                            role: OrdinaryMemberTestRole,
                                            expectedSHA256: String? = nil,
                                            maximumBytes: Int64 = Int64(StrapBackup.manualZIPMaxEntryBytes),
                                            cancellation: CheckedExportCancellation = .init(),
                                            fault: OrdinaryMemberTestFault = .none,
                                            prepare: (PersistenceDiagnostics.FileRecord, CheckedOrdinarySink) throws -> Void)
        throws -> (PersistenceDiagnostics.FileRecord, OrdinarySourceProof) {
        do {
            try cancellation.check()
            guard maximumBytes >= 0, maximumBytes <= Int64(StrapBackup.manualZIPMaxEntryBytes),
                  StrapBackup.allowedPath(role.logicalPath) else { throw Failure.budget }
            let source = try Directory(sourceParent), destination = try Directory(stageParent)
            let sourceAuthority = try NativeStage.ParentAuthority.admit(source)
            let destinationAuthority = try NativeStage.ParentAuthority.admit(destination)
            let a = source.canonical.pathComponents, b = destination.canonical.pathComponents
            let occupants = try destination.names(limit: Limits.standard.files)
            guard !source.initial.sameNode(destination.initial), !a.starts(with: b), !b.starts(with: a),
                  !occupants.contains(where: {
                      $0.hasPrefix("checked-ordinary-partial-")
                  }) else { throw Failure.occupied }
            let sourceRootStamp = try source.current()
            func requireExactSourceName() throws {
                try source.requireBinding(expected: sourceRootStamp)
                let names = try source.names(limit: Limits.standard.files)
                let expected = Data(role.sourceName.utf8)
                let aliases = names.filter {
                    checkedAliasKey($0) == checkedAliasKey(role.sourceName)
                }
                guard aliases.count == 1, Data(aliases[0].utf8) == expected
                else { throw Failure.changed }
                try source.requireBinding(expected: sourceRootStamp)
            }
            try requireExactSourceName()
            let originalStamp = try source.entry(role.sourceName)
            guard originalStamp.bytes <= maximumBytes else { throw Failure.budget }
            let fd = role.sourceName.withCString { openat(source.fd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard fd >= 0 else { throw Failure.changed }
            let original = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            func requireSource() throws {
                try cancellation.check()
                try sourceAuthority.requireCurrent()
                try source.requireBinding(expected: sourceRootStamp)
                var info = stat()
                guard fstat(fd, &info) == 0, Stamp(info, directory: false) == originalStamp,
                      try source.entry(role.sourceName) == originalStamp else { throw Failure.changed }
            }
            func readSource(_ count: Int) throws -> Data {
                guard count > 0, count <= BackupOrdinaryByteCopy.chunkBytes else { throw Failure.budget }
                try requireSource()
                let data = try original.read(upToCount: count) ?? Data()
                try requireSource()
                return data
            }
            try requireSource()
            try destinationAuthority.requireCurrent()
            guard let free = ChunkedBackupRepository.freeBytes(destination.url),
                  free > ChunkedBackupRepository.defaultReserveBytes,
                  originalStamp.bytes <= free - ChunkedBackupRepository.defaultReserveBytes
            else { throw Failure.capacity }
            let sink = try CheckedOrdinarySink.reserve(parent: destination, maximum: maximumBytes,
                cancellation: cancellation)
            var cleanupAttempted = false
            defer { if !cleanupAttempted { _ = sink.cleanup() } }
            let fingerprint = try BackupOrdinaryByteCopy.stream(expectedBytes: originalStamp.bytes,
                maximumBytes: maximumBytes, expectedSHA256: expectedSHA256,
                read: readSource, consume: sink.write, check: cancellation.check)
            try sink.seal(expected: fingerprint)
            switch fault {
            case .none: break
            case .cancelAfterSeal: cancellation.cancel()
            case .mutateOwnAfterSeal: try sink.mutateOwnSealedCreatorForTest()
            }
            try cancellation.check()
            // Demonstrate bounded scoped consumption and revocation without
            // exporting the mutable physical path or any held descriptor.
            let retired = try sink.withReader { reader -> CheckedVaultReader in
                var offset: Int64 = 0, hash = SHA256()
                while offset < fingerprint.bytes {
                    try cancellation.check()
                    let count = Int(min(Int64(BackupOrdinaryByteCopy.chunkBytes), fingerprint.bytes - offset))
                    let data = try reader.read(position: offset, count: count)
                    guard data.count == count else { throw Failure.changed }
                    hash.update(data: data); offset += Int64(count)
                }
                guard try reader.read(position: offset, count: 0).isEmpty,
                      hex(hash.finalize()) == fingerprint.sha256 else { throw Failure.changed }
                return reader
            }
            do {
                _ = try retired.read(position: 0, count: 0)
                throw Failure.corrupt
            } catch Failure.changed {}
            guard let count = Int(exactly: fingerprint.bytes) else { throw Failure.budget }
            let record = PersistenceDiagnostics.FileRecord(path: role.logicalPath, bytes: count, sha256: fingerprint.sha256)
            try prepare(record, sink)
            try requireSource()
            try original.seek(toOffset: 0)
            let terminal = try BackupOrdinaryByteCopy.stream(expectedBytes: fingerprint.bytes,
                maximumBytes: maximumBytes, expectedSHA256: fingerprint.sha256,
                read: readSource, consume: { _ in }, check: cancellation.check)
            guard terminal == fingerprint else { throw Failure.changed }
            try sink.requireVerified()
            try requireExactSourceName()
            try requireSource()
            cleanupAttempted = true
            guard sink.cleanup() else { throw Failure.changed }
            try requireExactSourceName()
            try requireSource()
            let proof = OrdinarySourceProof(verify: { rehash in
                try requireExactSourceName()
                try requireSource()
                if rehash {
                    try original.seek(toOffset: 0)
                    let actual = try BackupOrdinaryByteCopy.stream(expectedBytes: fingerprint.bytes,
                        maximumBytes: maximumBytes, expectedSHA256: fingerprint.sha256,
                        read: readSource, consume: { _ in }, check: cancellation.check)
                    guard actual == fingerprint else { throw Failure.changed }
                }
                try requireExactSourceName()
                try requireSource()
            })
            return (record, proof)
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch BackupOrdinaryByteCopy.Failure.budget { throw Failure.budget }
        catch BackupOrdinaryByteCopy.Failure.malformedIdentity { throw Failure.unsupported }
        catch { throw Failure.changed } // redact arbitrary file paths
    }
    static func testProtectedOrdinaryMember(sourceParent: URL, stageParent: URL,
                                            role: OrdinaryMemberTestRole,
                                            expectedSHA256: String? = nil,
                                            maximumBytes: Int64 = Int64(StrapBackup.manualZIPMaxEntryBytes),
                                            cancellation: CheckedExportCancellation = .init(),
                                            fault: OrdinaryMemberTestFault = .none)
        throws -> PersistenceDiagnostics.FileRecord {
        let (record, proof) = try withProtectedOrdinaryMember(sourceParent: sourceParent, stageParent: stageParent,
            role: role, expectedSHA256: expectedSHA256, maximumBytes: maximumBytes,
            cancellation: cancellation, fault: fault, prepare: { _, _ in })
        try proof.requireCurrent()
        return record
    }

    private static func addProtectedSyntheticPlist(parent: Directory, to output: CheckedArchiveWriter,
                                                   cancellation: CheckedExportCancellation)
        throws -> PersistenceDiagnostics.FileRecord {
        let sink = try CheckedOrdinarySink.reserve(parent: parent,
            maximum: Int64(PortableChunkedBackup.maximumManifestBytes), cancellation: cancellation)
        var cleanupAttempted = false
        defer { if !cleanupAttempted { _ = sink.cleanup() } }
        var hash = SHA256(), bytes: Int64 = 0
        let writer = try StreamingPreferencePlistWriter(sink: { data in
            try sink.write(data)
            hash.update(data: data); bytes += Int64(data.count)
        })
        defer { writer.abandon() }
        try writer.write(key: "strap.settings.v1", value: Data("synthetic-only".utf8))
        try writer.finish()
        let fingerprint = BackupOrdinaryByteCopy.Fingerprint(bytes: bytes, sha256: hex(hash.finalize()))
        try sink.seal(expected: fingerprint)
        guard let count = Int(exactly: bytes) else { throw Failure.budget }
        let record = PersistenceDiagnostics.FileRecord(path: "persisted-records.plist",
            bytes: count, sha256: fingerprint.sha256)
        try output.addOrdinary(record, from: sink)
        try sink.requireVerified()
        cleanupAttempted = true
        guard sink.cleanup() else { throw Failure.changed }
        return record
    }
    #endif

    #if DEBUG
    // Actual read-only namespace fault characterization. The fixture owns
    // any synthetic changes; this helper never exposes a source FD or writes.
    static func testCaptureCensus(documents: URL, afterAdmission: () throws -> Void = {}) throws {
        let cancellation = CheckedExportCancellation()
        let census = try CheckedCaptureCensus.admitSynthetic(documents: documents, cancellation: cancellation)
        try afterAdmission()
        try census.requireCurrent()
    }
    #endif

    #if DEBUG
    static func testStrictManifestStringCancellationThreshold() throws {
        try CheckedStoredZIP32.testEscapedStringCancellationThreshold()
    }

    enum StoredZIP32ParserTestFault: CaseIterable, Equatable {
        case none, localCRC, centralOffset, trailingByte, bodyByte
        case duplicateName, unlistedManifestFile, wrongTypedDigest, unsafePath, captureCaseAlias, captureFileAncestor
        case duplicateJSONKey, escapedDuplicateJSONKey, unknownJSONKey, nestedDuplicateJSONKey, nestedUnknownJSONKey
        case captureFullCaseFoldAlias
    }

    // Small synthetic canonical byte fixtures for the SAME independent
    // parser (no filesystem/protection/publication authority).
    static func testStoredZIP32Parser(fault: StoredZIP32ParserTestFault) throws {
        let marker = CheckedStoredZIP32.markerData
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "strap.settings.v1": Data("synthetic fixture".utf8)
        ], format: .xml, options: 0)
        let raw = Data([1, 2, 3, 4, 5])
        let digest = hex(SHA256.hash(data: raw))
        var name = "sleep-recovery/strap.days.v1-" + digest + ".json"
        if fault == .wrongTypedDigest {
            name = "sleep-recovery/strap.days.v1-" + String(repeating: "0", count: 64) + ".json"
        } else if fault == .unsafePath {
            name = "sleep-recovery/../synthetic.json"
        }
        var entries: [(String, Data)] = [(CheckedStoredZIP32.marker, marker),
            ("persisted-records.plist", plist), (name, raw)]
        if fault == .duplicateName { entries.append((name, raw)) }
        if fault == .captureCaseAlias {
            entries.append(("captures/session.bin", raw))
            entries.append(("captures/SESSION.BIN", raw))
        }
        if fault == .captureFullCaseFoldAlias {
            entries.append(("captures/Straße.bin", raw))
            entries.append(("captures/STRASSE.BIN", raw))
        }
        if fault == .captureFileAncestor {
            entries.append(("captures/session.bin", raw))
            entries.append(("captures/session.bin/child.json", raw))
        }
        var files = entries.map { PersistenceDiagnostics.FileRecord(path: $0.0,
            bytes: $0.1.count, sha256: hex(SHA256.hash(data: $0.1))) }
        if fault == .unlistedManifestFile { files.removeLast() }
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-checked-evidence-export-v1",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), bundleIdentifier: "synthetic",
            build: "fixture", algorithmVersion: 0, database: nil, files: files,
            persistedRecords: [], missing: [], note: "Synthetic transport only.", deviceIdentity: nil)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var manifestBytes = try encoder.encode(manifest)
        switch fault {
        case .duplicateJSONKey, .escapedDuplicateJSONKey, .unknownJSONKey:
            guard manifestBytes.last == 125 else { throw Failure.changed }
            manifestBytes.removeLast()
            let suffix: String
            switch fault {
            case .duplicateJSONKey: suffix = #","purpose":"strap-checked-evidence-export-v1"}"#
            case .escapedDuplicateJSONKey: suffix = #","\u0070urpose":"strap-checked-evidence-export-v1"}"#
            default: suffix = #","unknownField":0}"#
            }
            manifestBytes.append(contentsOf: suffix.utf8)
        case .nestedDuplicateJSONKey, .nestedUnknownJSONKey:
            guard var json = String(data: manifestBytes, encoding: .utf8),
                  let range = json.range(of: #""files":[{"#) else { throw Failure.changed }
            let injection = fault == .nestedDuplicateJSONKey ? #""b\u0079tes":0,"# : #""unknownNested":0,"#
            json.insert(contentsOf: injection, at: range.upperBound)
            manifestBytes = Data(json.utf8)
        default: break
        }
        entries.append(("manifest.json", manifestBytes))
        var zip = Data(), members = [CheckedStoredZIP32.Member]()
        for (path, body) in entries {
            let fp = try CheckedStoredZIP32.fingerprint(bytes: UInt64(body.count),
                readAt: { offset, length in
                    let start = Int(offset)
                    return body.subdata(in: start..<(start + length))
                }, check: {})
            let member = CheckedStoredZIP32.Member(path: path, bytes: UInt64(body.count),
                crc32: fp.0, sha256: fp.1, offset: UInt64(zip.count))
            members.append(member)
            zip.append(CheckedStoredZIP32.localHeader(member)); zip.append(body)
        }
        let central = UInt64(zip.count)
        for member in members { zip.append(CheckedStoredZIP32.centralHeader(member)) }
        let centralBytes = UInt64(zip.count) - central
        zip.append(CheckedStoredZIP32.endRecord(count: members.count,
            centralBytes: centralBytes, centralOffset: central))
        switch fault {
        case .localCRC: zip[14] ^= 1
        case .centralOffset: zip[Int(central) + 42] ^= 1
        case .trailingByte: zip.append(0)
        case .bodyByte: zip[30 + CheckedStoredZIP32.marker.utf8.count] ^= 1
        default: break
        }
        try CheckedStoredZIP32.verify(members: members, physicalBytes: UInt64(zip.count),
            check: {}, readAt: { offset, length in
                guard let start = Int(exactly: offset), start <= zip.count,
                      length >= 0, length <= zip.count - start else { throw Failure.corrupt }
                return zip.subdata(in: start..<(start + length))
            })
    }
    #endif

    #if DEBUG
    // Disposable native transport characterization, not a backup API.
    // No caller-supplied path/prepare hook or restore authority. The actual
    // archive is explicitly marked incompatible with existing restore
    // preflight, before it can extract any entry.
    enum CheckedTransportTestFault {
        case none, cancelBeforePublication, mutateOwnCreatorAfterSeal
    }

    static func testCheckedVaultTransport(source: URL, stageParent: URL,
                                          ordinarySource: URL? = nil, captureDocuments: URL? = nil,
                                          cancellation: CheckedExportCancellation = .init(),
                                          fault: CheckedTransportTestFault = .none)
        throws -> URL {
        do {
            try cancellation.check()
            let parent = try Directory(stageParent)
            let names = try parent.names(limit: Limits.standard.files)
            guard !names.contains(where: {
                $0.hasPrefix("checked-vault-") || $0.hasPrefix("checked-evidence-") || $0.hasPrefix("checked-ordinary-partial-")
            }) else { throw Failure.occupied }
            let captureCensus = try captureDocuments.map {
                try CheckedCaptureCensus.admitSynthetic(documents: $0, cancellation: cancellation)
            }
            let standard = Limits.standard
            let captureBytes = captureCensus?.logicalBytes ?? 0
            let reservedMetadata = ordinarySource == nil ? 3 : 4
            let remainingMembers = CheckedArchiveWriter.maximumMembers - reservedMetadata - (captureCensus?.memberCount ?? 0)
            let decodedBudget = min(standard.totalDecodedBytes,
                Int64(PortableChunkedBackup.maximumPhysicalZIPBytes) - 64 * 1024 * 1024) - captureBytes
            guard remainingMembers > 0, decodedBudget > 0 else { throw Failure.budget }
            let limits = Limits(encodedBytes: standard.encodedBytes, decodedBytes: standard.decodedBytes,
                totalDecodedBytes: decodedBudget, files: remainingMembers,
                totalEncodedBytes: min(standard.totalEncodedBytes, decodedBudget * 2 + 64 * 1024 * 1024))
            let output = try CheckedArchiveWriter.reserve(parent: parent, cancellation: cancellation)
            var complete = false
            defer { if !complete { output.retainOrCleanupFailedPartial() } }
            var ordinaryProofs = [OrdinarySourceProof]()
            let (_, proof) = try withOwnedCopyEngine(source: source, stageParent: stageParent,
                limits: limits, nativeProtected: true, checkedArchive: true,
                checkedCancellation: cancellation, check: cancellation.check,
                prepare: { copy, directory, stamps, native in
                    guard let native else { throw Failure.changed }
                    let access = CheckedVaultReadAccess(records: copy.records, directory: directory,
                        native: native, stamps: stamps, cancellation: cancellation)
                    defer { access.revoke() }
                    let marker = CheckedStoredZIP32.markerData
                    try output.addSyntheticMetadata(marker, path: CheckedArchiveWriter.marker)
                    let plist = try addProtectedSyntheticPlist(parent: parent, to: output, cancellation: cancellation)
                    var files = [
                        PersistenceDiagnostics.FileRecord(path: CheckedArchiveWriter.marker, bytes: marker.count,
                            sha256: hex(SHA256.hash(data: marker))),
                        plist
                    ]
                    if let ordinarySource {
                        let (file, proof) = try withProtectedOrdinaryMember(sourceParent: ordinarySource,
                            stageParent: stageParent, role: .legacyHistory, cancellation: cancellation,
                            prepare: { record, sink in try output.addOrdinary(record, from: sink) })
                        files.append(file)
                        ordinaryProofs.append(proof)
                    }
                    if let captureCensus {
                        let (capturedFiles, proof) = try captureCensus.copyToArchive(parent: parent, output: output)
                        // No ownership assertion for these raw copies. The
                        // real caller still runs the required SQLite fence.
                        files.append(contentsOf: capturedFiles)
                        ordinaryProofs.append(proof)
                    }
                    for record in access.records {
                        try output.addNormalized(record, from: access)
                        guard let bytes = Int(exactly: record.bytes) else { throw Failure.budget }
                        files.append(.init(path: "sleep-recovery/" + record.name, bytes: bytes,
                            sha256: record.sha256))
                    }
                    // A retained reader loses its scope even if the caller
                    // retained an object, not just a Swift nonescaping closure.
                    guard let first = access.records.first else { throw Failure.changed }
                    let retained = try access.withReader(name: first.name) { $0 }
                    do {
                        _ = try retained.read(position: 0, count: 0)
                    } catch Failure.changed {
                        access.revoke()
                        do {
                            _ = try access.withReader(name: first.name) { $0 }
                            throw Failure.corrupt // accidental post-scope admission
                        } catch Failure.changed {
                            // The whole access capability is now revoked too.
                        }
                        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1,
                            purpose: "strap-checked-evidence-export-v1",
                            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                            bundleIdentifier: "synthetic", build: "fixture", algorithmVersion: 0,
                            database: nil, files: files, persistedRecords: [], missing: [],
                            note: "Synthetic transport only; not a restorable backup.", deviceIdentity: nil)
                        let encoder = JSONEncoder()
                        encoder.dateEncodingStrategy = .iso8601
                        encoder.outputFormatting = [.sortedKeys]
                        try output.addSyntheticMetadata(try encoder.encode(manifest), path: "manifest.json")
                        try output.seal()
                        return
                    }
                    throw Failure.changed
                })
            guard let proof else { throw Failure.changed }
            switch fault {
            case .none: break
            case .cancelBeforePublication: cancellation.cancel()
            case .mutateOwnCreatorAfterSeal: try output.mutateOwnCreatorAfterSealForTest()
            }
            try cancellation.check()
            let url = try output.publish(source: proof, ordinary: ordinaryProofs)
            complete = true
            return url
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.changed }
    }
    #endif

    /// Derived copy for internal admission only. An actual backup integration
    /// must still use an app-owned protected/excluded staging root, verify its
    /// complete manifest/transport and bind the current source census through
    /// receipt publication. No generic cleanup or restore permission follows.
    struct Copy {
        let directory: URL
        let records: [LogicalRecord]
    }

    #if DEBUG
    /// Isolated actual source/copy engine. The caller must supply an owned
    /// private staging parent. No production caller exists yet; physical
    /// Complete/exclusion, crash cleanup and transport admission are separate.
    /// The callback is NONAUTHORITATIVE preparation only. It must never
    /// publish a manifest, commit, receipt, ZIP, external handoff, or restore;
    /// only the final sweep after it can complete this private-copy scope.
    /// A failed operation retains its derived private partial without guessing
    /// cleanup ownership. No source node is opened writable or removed.
    static func withOwnedCopy<Value>(source: URL, stageParent: URL, limits: Limits = .standard,
                                     check: () throws -> Void = {},
                                     prepare: (Copy) throws -> Value) throws -> Value {
        do {
            return try withOwnedCopyEngine(source: source, stageParent: stageParent, limits: limits,
                nativeProtected: false, checkedArchive: false, check: check,
                prepare: { copy, _, _, _ in try prepare(copy) }).0
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.changed } // redact internal Foundation/callback paths
    }

    /// Distinct native-protected private preparation. No caller can turn
    /// physical checks off; a simulator without real metadata must HOLD.
    /// The same-parent rename is only of this operation-owned stage, not the
    /// enclosing application's pending backup root.
    static func withProtectedOwnedCopy<Value>(source: URL, stageParent: URL, limits: Limits = .standard,
                                              check: () throws -> Void = {},
                                              prepare: (Copy) throws -> Value) throws -> Value {
        do {
            return try withOwnedCopyEngine(source: source, stageParent: stageParent, limits: limits,
                nativeProtected: true, checkedArchive: false, check: check,
                prepare: { copy, _, _, _ in try prepare(copy) }).0
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.changed }
    }

    /// Empty, synthetic harness-only, actual native metadata preflight.
    /// Tests may skip ONLY a protectionUnavailable here. Later failures in
    /// the admitted copy are real failures, never a platform skip.
    static func testNativeProtectionReadiness(stageParent: URL) throws {
        let parent = try Directory(stageParent)
        let authority = try NativeStage.ParentAuthority.admit(parent)
        try authority.requireCurrent()
        let name = "vault-readiness-" + UUID().uuidString
        guard name.withCString({ mkdirat(parent.fd, $0, mode_t(0o700)) }) == 0
        else { throw Failure.occupied }
        let fd = name.withCString { openat(parent.fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        guard fd >= 0 else { throw Failure.occupied }
        let stage = try Directory(stageParent.appendingPathComponent(name, isDirectory: true), admittedFD: fd)
        let owner = NativeStage(authority: authority, stage: stage, name: name)
        var cleanupAttempted = false
        defer { if !cleanupAttempted { _ = owner.cleanupOwnedPartial() } }
        try owner.protectEmptyRoot()
        try owner.requireBeforeCreate()
        let leaf = "empty"
        let creator = leaf.withCString { openat(stage.fd, $0,
            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }
        guard creator >= 0 else { throw Failure.occupied }
        defer { close(creator) }
        var info = stat()
        guard fstat(creator, &info) == 0, let born = Stamp(info, directory: false),
              born.bytes == 0, try stage.entry(leaf) == born else { throw Failure.changed }
        let seal = try owner.protectCreator(name: leaf, fd: creator, born: born)
        try owner.verifyCreator(name: leaf, fd: creator, expected: seal)
        cleanupAttempted = true
        guard owner.cleanupOwnedPartial() else { throw Failure.changed }
    }
    #endif

    private static func withOwnedCopyEngine<Value>(source: URL, stageParent: URL, limits: Limits,
                                                   nativeProtected: Bool, checkedArchive: Bool,
                                                   checkedCancellation: CheckedExportCancellation? = nil,
                                                   check: () throws -> Void,
                                                   prepare: (Copy, Directory, [String: Stamp], NativeStage?) throws -> Value)
        throws -> (Value, CheckedSourceProof?) {
        func trustedCheck() throws {
            try terminalCheck()
            if checkedArchive { try checkedCancellation?.check() }
        }
        guard limits.valid else { throw Failure.budget }
        try check()
        let origin = try Directory(source), parent = try Directory(stageParent)
        let a = origin.canonical.pathComponents, b = parent.canonical.pathComponents
        guard !origin.initial.sameNode(parent.initial), !b.starts(with: a),
              !a.starts(with: b) else { throw Failure.unsupported }
        let sourceDirectoryStamp = try origin.current()
        let sourceNames = try origin.names(limit: limits.files)
        let leaves = try sourceNames.map(leaf)
        if checkedArchive {
            guard nativeProtected, checkedCancellation != nil, leaves.contains(where: { $0.compressed }),
                  leaves.allSatisfy({ $0.claimedDigest != nil }) else { throw Failure.unsupported }
        }
        let sourceAncestry: NativeStage.ParentAuthority?
        if checkedArchive { sourceAncestry = try NativeStage.ParentAuthority.admit(origin) }
        else { sourceAncestry = nil }
        var sourceStamps = [String: Stamp]()
        var encodedWork: Int64 = 0
        var rawTargets = [String: String]()
        var groups = [String: [Leaf]]()
        for member in leaves {
            try check()
            let folded = member.raw.precomposedStringWithCanonicalMapping.lowercased()
            if let prior = rawTargets[folded], Data(prior.utf8) != Data(member.raw.utf8) {
                throw Failure.unsupported
            }
            rawTargets[folded] = member.raw
            let stamp = try origin.entry(member.source)
            guard stamp.bytes <= (member.compressed ? limits.encodedBytes : limits.decodedBytes),
                  stamp.bytes <= limits.totalEncodedBytes - encodedWork
            else { throw Failure.budget }
            encodedWork += stamp.bytes
            sourceStamps[member.source] = stamp
            groups[member.raw, default: []].append(member)
        }
        try origin.requireBinding(expected: sourceDirectoryStamp)
        let authority: NativeStage.ParentAuthority?
        if nativeProtected { authority = try NativeStage.ParentAuthority.admit(parent) }
        else { authority = nil }
        let name = (checkedArchive ? "checked-vault-partial-" : "vault-normalization-") + UUID().uuidString
        try parent.requireBinding()
        try authority?.requireCurrent()
        guard name.withCString({ mkdirat(parent.fd, $0, mode_t(0o700)) }) == 0
        else { throw Failure.occupied }
        // No arbitrary callback between exclusive reservation and open.
        let stageFD = name.withCString { openat(parent.fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        guard stageFD >= 0 else { throw Failure.occupied }
        let stage = try Directory(stageParent.appendingPathComponent(name, isDirectory: true), admittedFD: stageFD)
        guard (stage.initial.mode & mode_t(0o777)) == mode_t(0o700),
              try stage.names(limit: 1).isEmpty else { throw Failure.occupied }
        let nativeStage = authority.map { NativeStage(authority: $0, stage: stage, name: name) }
        var completed = false
        var callbackEntered = false
        // A synthetic callback can escape the pathname. Even if the bytes
        // later match, do not infer exclusive cleanup after that boundary.
        defer { if !completed && !callbackEntered { _ = nativeStage?.cleanupOwnedPartial() } }
        try nativeStage?.protectEmptyRoot()
        var records = [LogicalRecord](), outputStamps = [String: Stamp]()
        var total: Int64 = 0
        func requireCapacity(_ next: Int64) throws {
            guard let free = ChunkedBackupRepository.freeBytes(stage.url),
                  free > ChunkedBackupRepository.defaultReserveBytes,
                  next <= free - ChunkedBackupRepository.defaultReserveBytes
            else { throw Failure.capacity }
        }
        for raw in groups.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try check()
            guard let members = groups[raw], members.count <= 2,
                  let primary = members.first(where: { !$0.compressed }) ?? members.first,
                  let expected = sourceStamps[primary.source] else { throw Failure.unsupported }
            try requireCapacity(Int64(chunkBytes))
            try stage.requireBinding()
            try nativeStage?.requireBeforeCreate()
            let outputFD = raw.withCString { openat(stage.fd, $0,
                O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600)) }
            guard outputFD >= 0 else { throw Failure.occupied }
            let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
            defer { try? output.close() }
            var value = stat()
            guard fstat(outputFD, &value) == 0, let created = Stamp(value, directory: false),
                  (created.mode & mode_t(0o777)) == mode_t(0o600),
                  created.bytes == 0, try stage.entry(raw) == created else { throw Failure.occupied }
            var written: Int64 = 0
            var ownedStamp = try nativeStage?.protectCreator(name: raw, fd: outputFD, born: created) ?? created
            func requireOutput() throws {
                var observed = stat()
                guard fstat(outputFD, &observed) == 0, Stamp(observed, directory: false) == ownedStamp,
                      try stage.entry(raw) == ownedStamp else { throw Failure.changed }
            }
            let record = try origin.read(primary, expected: expected, limits: limits, sink: { data in
                try check()
                try requireOutput()
                guard Int64(data.count) <= limits.totalDecodedBytes - total - written else { throw Failure.budget }
                try requireCapacity(Int64(data.count))
                try requireOutput()
                try nativeStage?.verifyCreator(name: raw, fd: outputFD, expected: ownedStamp)
                try output.write(contentsOf: data)
                written += Int64(data.count)
                // Capture the stamp from the original creator immediately
                // after our own write, never after a later arbitrary callback.
                var observed = stat()
                guard fstat(outputFD, &observed) == 0, let stamp = Stamp(observed, directory: false),
                      created.sameNode(stamp), stamp.bytes == written,
                      try stage.entry(raw) == stamp else { throw Failure.changed }
                try nativeStage?.advanceCreator(name: raw, previous: ownedStamp, written: stamp)
                ownedStamp = stamp
            }, check: check)
            guard record.bytes == written else { throw Failure.changed }
            // When raw and compressed counterparts coexist, prove both actual
            // logical byte identities. Neither source is overwritten or dropped.
            for alternate in members where alternate.source != primary.source {
                guard let stamp = sourceStamps[alternate.source] else { throw Failure.changed }
                let other = try origin.read(alternate, expected: stamp, limits: limits, sink: { _ in }, check: check)
                guard other == record else { throw Failure.corrupt }
            }
            try requireOutput()
            try output.synchronize()
            try requireOutput()
            try check()
            try requireOutput()
            let sealed = ownedStamp
            try nativeStage?.verifyCreator(name: raw, fd: outputFD, expected: sealed)
            try output.seek(toOffset: 0)
            let outputLeaf = try leaf(raw)
            let reread = try stream(leaf: outputLeaf, encodedSize: written, limits: limits,
                read: { try output.read(upToCount: $0) ?? Data() }, consume: { _ in }, check: check)
            try check()
            guard reread == record, fstat(outputFD, &value) == 0,
                  Stamp(value, directory: false) == sealed,
                  try stage.entry(raw) == sealed else { throw Failure.changed }
            try nativeStage?.verifyCreator(name: raw, fd: outputFD, expected: sealed)
            outputStamps[raw] = sealed
            records.append(record)
            total += written
        }
        var finalStage = stage
        var stageStamp = try stage.current()
        func requireCurrent(rehash: Bool = false) throws {
            try origin.requireBinding(expected: sourceDirectoryStamp)
            try parent.requireBinding()
            try finalStage.requireBinding(expected: stageStamp)
            guard try origin.exactNames(sourceNames, limit: limits.files),
                  try finalStage.exactNames(records.map(\.name), limit: limits.files)
            else { throw Failure.changed }
            for (member, stamp) in sourceStamps {
                guard try origin.entry(member) == stamp else { throw Failure.changed }
            }
            for (member, stamp) in outputStamps {
                guard try finalStage.entry(member) == stamp else { throw Failure.changed }
            }
            if let nativeStage {
                try nativeStage.verifyCurrent(records: records, expected: outputStamps, limits: limits, rehash: rehash, cancellation: checkedCancellation)
            } else if rehash {
                for record in records {
                    guard let stamp = outputStamps[record.name] else { throw Failure.changed }
                    let raw = try leaf(record.name)
                    let actual = try finalStage.read(raw, expected: stamp, limits: limits, sink: { _ in }, check: trustedCheck)
                    guard actual == record else { throw Failure.changed }
                }
            }
            if rehash {
                // Terminal proof also independently rereads every original
                // representation, including the equivalent compressed member.
                // It is the same bounded encoded inventory admitted before
                // staging, repeated with no arbitrary callback. Task
                // cancellation remains observable through the trusted token.
                let expected = Dictionary(uniqueKeysWithValues: records.map { ($0.name, $0) })
                for member in leaves {
                    try trustedCheck()
                    guard let stamp = sourceStamps[member.source], let record = expected[member.raw]
                    else { throw Failure.changed }
                    let actual = try origin.read(member, expected: stamp, limits: limits, sink: { _ in }, check: trustedCheck)
                    guard actual == record else { throw Failure.changed }
                }
                try nativeStage?.verifyCurrent(records: records, expected: outputStamps, limits: limits, cancellation: checkedCancellation)
            }
            try trustedCheck()
            // No arbitrary callback after the final logical reads. Recheck
            // the entire original source and exact derived namespace/stamps.
            guard try origin.exactNames(sourceNames, limit: limits.files),
                  try finalStage.exactNames(records.map(\.name), limit: limits.files)
            else { throw Failure.changed }
            for (member, stamp) in sourceStamps {
                guard try origin.entry(member) == stamp else { throw Failure.changed }
            }
            for (member, stamp) in outputStamps {
                guard try finalStage.entry(member) == stamp else { throw Failure.changed }
            }
            try origin.requireBinding(expected: sourceDirectoryStamp)
            try finalStage.requireBinding(expected: stageStamp)
            try authority?.requireCurrent()
            try sourceAncestry?.requireCurrent()
        }
        try check()
        try requireCurrent()
        if let nativeStage {
            finalStage = try nativeStage.renameVerified(records: records, expected: outputStamps,
                limits: limits, destinationPrefix: checkedArchive ? "checked-vault-ready-" : "vault-verified-",
                check: check)
            stageStamp = try finalStage.current()
            try check()
            try requireCurrent()
        }
        callbackEntered = !checkedArchive
        let result = try prepare(.init(directory: finalStage.url, records: records),
            finalStage, outputStamps, nativeStage)
        try check()
        try requireCurrent(rehash: true)
        if checkedArchive {
            // The internal checked-archive path exposes no URL or writable
            // descriptor; every read capability has already been revoked.
            guard let nativeStage else { throw Failure.changed }
            completed = true // no blind retry on uncertain cleanup
            guard nativeStage.cleanupOwnedPartial() else { throw Failure.changed }
            try trustedCheck()
            try origin.requireBinding(expected: sourceDirectoryStamp)
            guard try origin.exactNames(sourceNames, limit: limits.files) else { throw Failure.changed }
            for (member, stamp) in sourceStamps {
                guard try origin.entry(member) == stamp else { throw Failure.changed }
            }
            try sourceAncestry?.requireCurrent()
        }
        completed = true
        let proof = sourceAncestry.map {
            CheckedSourceProof(root: origin, ancestry: $0, rootStamp: sourceDirectoryStamp,
                names: sourceNames, stamps: sourceStamps, limit: limits.files)
        }
        return (result, proof)
    }
}

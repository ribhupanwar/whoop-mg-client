import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Serial buffered disk writer. A flush is an ordered fence covering every
/// admitted byte ahead of it. Only a successful fsync can authorize an ACK.
final class CaptureWriter {
    enum Format { case jsonl, compact }

    // Narrow fault-injection seam; production uses the real FileHandle and filesystem.
    struct DiskOperations {
        var write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
        var synchronize: (FileHandle) throws -> Void = { try $0.synchronize() }
        var attributes: (URL) throws -> [FileAttributeKey: Any] = {
            try FileManager.default.attributesOfItem(atPath: $0.path)
        }
        var close: (FileHandle) throws -> Void = { try $0.close() }
        // Deterministic fixture seams, default production naming unchanged.
        var filenameDate: () -> Date = { Date() }
        var filenameID: () -> UUID = { UUID() }
    }

    typealias FileCheckpoint = (url: URL, size: Int64, modified: Double)

    let url: URL
    private let format: Format
    private let handle: FileHandle
    private let diskOperations: DiskOperations
    private let closeRegistration: CaptureCloseAuthority.Registration?
    private let openedIdentity: CaptureCloseAuthority.Stamp?
    private let started = ProcessInfo.processInfo.systemUptime
    private let queue = DispatchQueue(label: "com.ribhupanwar.strap.capture", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let stateLock = NSLock()
    private var isClosed = false
    private var writeFailed = false
    private var queueOverloaded = false
    private var queuedBytes = 0
    private var queuedRecords = 0
    private var peakQueuedBytes = 0
    private var workScheduled = false
    private var scheduledWake: DispatchWorkItem?
    private var wakeGeneration: UInt64 = 0
    private var pending: [Work] = []
    private let queueBudgetBytes: Int
    private static let queueRecordLimit = 32_768
    private var buffer = Data()
    private var batchLimit = 16 * 1024
    private static let hexDigits = Array("0123456789abcdef".utf8)

    private enum Work {
        case record(cost: Int, encode: () throws -> Void)
        case flush((Bool) -> Void)
        case checkpoint((FileCheckpoint?) -> Void)
        case close(((URL, Int64, Double) -> Void)?)
    }

    var acceptsWrites: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !isClosed && !writeFailed && !queueOverloaded
    }

    var pressure: (high: Bool, peakBytes: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (queueOverloaded || queuedBytes >= queueBudgetBytes - queueBudgetBytes / 4 ||
                queuedRecords >= Self.queueRecordLimit * 3 / 4, peakQueuedBytes)
    }

    init?(directory: URL? = nil, prefix: String = "capture", queueBudgetBytes: Int = 16 * 1024 * 1024,
          format: Format = .jsonl, diskOperations: DiskOperations = DiskOperations()) {
        self.diskOperations = diskOperations
        self.queueBudgetBytes = max(1, queueBudgetBytes)
        self.format = format
        let manager = FileManager.default
        guard let directory = directory ?? manager.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("captures", isDirectory: true) else { return nil }
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let ext = format == .compact ? CaptureRecord.fileExtension : "jsonl"
        let url = directory.appendingPathComponent(
            "\(prefix)-\(formatter.string(from: diskOperations.filenameDate()))-\(diskOperations.filenameID().uuidString).\(ext)"
        )
        // This is a per-path identity/lease admission only. It never waits for
        // a different writer, and capacity exhaustion disables proof rather
        // than changing ordinary unique capture creation.
        let registration: CaptureCloseAuthority.Registration?
        switch CaptureCloseAuthority.shared.begin(url) {
        case .denied: return nil
        case .untracked: registration = nil
        case .tracked(let value): registration = value
        }
        guard manager.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            if let registration { CaptureCloseAuthority.shared.failedOpen(registration) }
            return nil
        }
        self.url = url
        self.handle = handle
        self.closeRegistration = registration
        self.openedIdentity = registration == nil ? nil : CaptureCloseAuthority.Stamp.descriptor(handle.fileDescriptor)
        if format == .compact { buffer.append(CaptureRecord.fileHeader) }
    }

    @discardableResult
    func chunk(_ bytes: Data, uuid: String) -> Double {
        let time = elapsed
        enqueue(cost: bytes.count + uuid.utf8.count + 256) {
            if self.format == .compact {
                try CaptureRecord.append(.chunk, channel: uuid, seconds: time, payload: bytes, to: &self.buffer)
            } else {
                try self.appendJSON(["t": time, "uuid": uuid, "chunk": Self.hex(bytes)])
            }
        }
        return time
    }

    func frame(_ inner: [UInt8], uuid: String, notificationTime: Double? = nil) {
        let time = notificationTime ?? elapsed
        enqueue(cost: inner.count + uuid.utf8.count + 256) {
            if self.format == .compact {
                try CaptureRecord.append(.frame, channel: uuid, seconds: time, payload: Data(inner), to: &self.buffer)
            } else {
                let frame: [String: Any] = [
                    "t": time, "uuid": uuid, "packet_type": inner.first.map { Int($0) } ?? NSNull(),
                    "seq": inner.count > 1 ? Int(inner[1]) : NSNull(),
                    "opcode": inner.count > 2 ? Int(inner[2]) : NSNull(),
                    "len": inner.count, "inner": Self.hex(inner)
                ]
                try self.appendJSON(["frame": frame])
            }
        }
    }

    func marker(_ label: String, metadata: [String: Any] = [:]) {
        var payload = metadata
        payload["t"] = elapsed
        payload["marker"] = label
        guard let encoded = try? JSONSerialization.data(withJSONObject: payload) else {
            markWriteFailed()
            return
        }
        let time = elapsed
        enqueue(cost: encoded.count + 256) {
            if self.format == .compact {
                try CaptureRecord.append(.marker, channel: "", seconds: time, payload: encoded, to: &self.buffer)
            } else {
                self.buffer.append(encoded)
                self.buffer.append(0x0A)
            }
        }
    }

    private func enqueue(cost: Int, _ encode: @escaping () throws -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed, !writeFailed, !queueOverloaded else { return }
        guard cost >= 0, cost <= queueBudgetBytes - queuedBytes, queuedRecords < Self.queueRecordLimit else {
            queueOverloaded = true
            return
        }
        queuedBytes += cost
        queuedRecords += 1
        peakQueuedBytes = max(peakQueuedBytes, queuedBytes)
        pending.append(.record(cost: cost, encode: encode))
        scheduleWorker()
    }

    func flushToDisk(completion: @escaping (Bool) -> Void) {
        stateLock.lock()
        pending.append(.flush(completion))
        scheduleWorker(urgent: true)
        stateLock.unlock()
    }

    /// Report only the positive-length prefix observed on the writer queue after fsync.
    /// Unlike a later main-queue stat, it cannot include subsequent buffered writes.
    func flushCheckpointToDisk(completion: @escaping (FileCheckpoint?) -> Void) {
        stateLock.lock()
        pending.append(.checkpoint(completion))
        scheduleWorker(urgent: true)
        stateLock.unlock()
    }

    func close(completion: ((URL, Int64, Double) -> Void)? = nil) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        pending.append(.close(completion))
        scheduleWorker(urgent: true)
    }

    /// Caller holds stateLock. Amortize queue wakeups under load with a short,
    /// bounded coalescing window. The backlog includes the in-flight batch.
    private func scheduleWorker(urgent: Bool = false) {
        guard !workScheduled || (urgent && scheduledWake != nil) else { return }
        scheduledWake?.cancel()
        scheduledWake = nil
        workScheduled = true
        wakeGeneration &+= 1
        let generation = wakeGeneration
        if urgent {
            queue.async { [self] in runWorker(generation) }
        } else {
            let work = DispatchWorkItem { [self] in runWorker(generation) }
            scheduledWake = work
            queue.asyncAfter(deadline: .now() + .milliseconds(2), execute: work)
        }
    }

    private func runWorker(_ generation: UInt64) {
        stateLock.lock()
        let current = wakeGeneration == generation
        if current { scheduledWake = nil }
        stateLock.unlock()
        if current { drain() }
    }

    private func drain() {
        while true {
            stateLock.lock()
            guard !pending.isEmpty else {
                workScheduled = false
                stateLock.unlock()
                return
            }
            let work = pending
            pending = []
            batchLimit = min(256 * 1024, max(16 * 1024, queuedBytes / 2))
            var diskHealthy = !writeFailed
            stateLock.unlock()

            var completedBytes = 0
            var completedRecords = 0
            for item in work {
                switch item {
                case .record(let cost, let encode):
                    completedBytes += cost
                    completedRecords += 1
                    guard diskHealthy else { continue }
                    do {
                        try encode()
                        if buffer.count >= batchLimit { try writeBuffer() }
                    } catch {
                        diskHealthy = false
                        markWriteFailed()
                    }
                case .flush(let completion):
                    var saved = false
                    if diskHealthy && acceptsWrites {
                        do {
                            try writeBuffer()
                            try diskOperations.synchronize(handle)
                            saved = acceptsWrites
                        } catch {
                            diskHealthy = false
                            markWriteFailed()
                        }
                    }
                    let result = saved
                    DispatchQueue.main.async { completion(result) }
                case .checkpoint(let completion):
                    var checkpoint: FileCheckpoint? = nil
                    if diskHealthy && acceptsWrites {
                        do {
                            try writeBuffer()
                            try diskOperations.synchronize(handle)
                            if acceptsWrites {
                                checkpoint = durableFileCheckpoint()
                            }
                        } catch {
                            diskHealthy = false
                            markWriteFailed()
                        }
                    }
                    let result = checkpoint
                    DispatchQueue.main.async { completion(result) }
                case .close(let completion):
                    if diskHealthy {
                        do {
                            try writeBuffer()
                            try diskOperations.synchronize(handle)
                        } catch {
                            diskHealthy = false
                            markWriteFailed()
                        }
                    }
                    // The close work item is ordered after every admitted
                    // record. Merely retiring the owner's writer pointer or
                    // setting isClosed is NOT a closed-file proof.
                    let descriptor = handle.fileDescriptor
                    let finalIdentity = closeRegistration == nil ? nil : CaptureCloseAuthority.Stamp.descriptor(descriptor)
                    var actuallyClosed = false
                    do {
                        try diskOperations.close(handle)
                        // A reported success without actually closing the
                        // original descriptor cannot authorize a close receipt.
                        // Immediate descriptor reuse conservatively withholds it.
                        if closeRegistration != nil {
                            actuallyClosed = fcntl(descriptor, F_GETFD) == -1 && errno == EBADF
                        }
                    } catch {
                        diskHealthy = false
                        markWriteFailed()
                    }
                    // isClosed is already true; check failure/overload independently.
                    stateLock.lock()
                    let eligible = diskHealthy && !writeFailed && !queueOverloaded
                    stateLock.unlock()
                    // Preserve the legacy metadata callback's evaluation and
                    // also require its positive, matching size for a proof.
                    // Obtain it before final file identity is checked, never
                    // let a custom attributes callback follow proof publication.
                    let checkpoint = eligible && (completion != nil || closeRegistration != nil)
                        ? durableFileCheckpoint() : nil
                    if let registration = closeRegistration {
                        if eligible, actuallyClosed, buffer.isEmpty,
                           let openedIdentity, let finalIdentity, let checkpoint,
                           checkpoint.size == finalIdentity.bytes,
                           openedIdentity.sameObject(as: finalIdentity),
                           CaptureCloseAuthority.Stamp.path(url) == finalIdentity {
                            CaptureCloseAuthority.shared.finished(registration, stamp: finalIdentity)
                        } else {
                            CaptureCloseAuthority.shared.failedClose(registration)
                        }
                    }
                    // The preexisting durability-checkpoint callback and ACK
                    // semantics are not authorized by the new proof receipt.
                    if let completion, let checkpoint {
                        DispatchQueue.main.async {
                            completion(checkpoint.url, checkpoint.size, checkpoint.modified)
                        }
                    } else if completion != nil {
                        NSLog("STRAP capture close: durable checkpoint unavailable")
                    }
                }
            }
            // Push short batches to the kernel too, so app termination does
            // not strand a mostly empty buffer between firmware boundaries.
            if diskHealthy && !buffer.isEmpty {
                do { try writeBuffer() }
                catch { markWriteFailed() }
            }
            stateLock.lock()
            queuedBytes -= completedBytes
            queuedRecords -= completedRecords
            stateLock.unlock()
        }
    }

    /// In-process, exact writer-generation closure evidence only. Missing
    /// evidence (including a prior process or evicted receipt) is unknown, never
    /// an assertion of closure, source ownership, or backup validity.
    static func closedCaptureReceipt(for url: URL) -> ClosedCaptureReceipt? {
        CaptureCloseAuthority.shared.receipt(for: url)
    }

    /// A synchronous lease blocks only a new CaptureWriter on this exact path,
    /// not unrelated captures. The caller still must prove content/ownership
    /// and recheck isCurrent at its own later authority boundary. No existing
    /// ingest, backup, restore, or scheduling caller uses this prototype.
    static func withClosedCaptureLease<T>(_ receipt: ClosedCaptureReceipt,
                                          cancelled: () -> Bool = { false },
                                          operation: (ClosedCaptureLease) throws -> T) throws -> T {
        if cancelled() { throw CancellationError() }
        let lease = try CaptureCloseAuthority.shared.acquire(receipt)
        var released = false
        defer { if !released { _ = CaptureCloseAuthority.shared.release(lease) } }
        if cancelled() { throw CancellationError() }
        guard lease.isCurrent else { throw ClosedCaptureLease.Failure() }
        let result = try operation(lease)
        if cancelled() { throw CancellationError() }
        // Validate the final identity and retire this lease in one lock
        // operation, with no further caller callback. The returned result
        // never makes an escaped lease valid beyond this operation.
        let validAtRelease = CaptureCloseAuthority.shared.release(lease)
        released = true
        guard validAtRelease else { throw ClosedCaptureLease.Failure() }
        return result
    }

    /// New, process-local, read-only evidence authority. Startup restore is
    /// the only production admission; it runs before live stores are created.
    /// Never create a missing capture root or infer historical close/fsync.
    static func beginPriorCaptureReadStartupRestore() throws -> UUID {
        try CaptureCloseAuthority.shared.beginStartupRestore()
    }
    /// Actual startup-only writer exclusion, never a historical close receipt.
    static func requireStartupRestoreWriterExclusion(_ token: UUID, captureRoot: URL) throws {
        try CaptureCloseAuthority.shared.requireStartupRestoreWriterExclusion(token, captureRoot: captureRoot)
    }
    static func finishPriorCaptureReadStartupRestore(_ token: UUID, captureRoot: URL?) {
        CaptureCloseAuthority.shared.finishStartupRestore(token, root: captureRoot)
    }

    /// Explicit internal read-only scope for an existing top-level capture.
    /// No current writer / pending admission, no inferred old close receipt.
    /// Still requires separate current source/checkpoint and prior independent
    /// proof; successful read alone is not a backup or repair authorization.
    static func withExistingCaptureReadLease<T>(filename: String,
                                                cancelled: () -> Bool = { false },
                                                operation: (ExistingCaptureReadLease) throws -> T) throws -> T {
        if cancelled() { throw CancellationError() }
        let lease = try CaptureCloseAuthority.shared.acquireExisting(filename)
        var released = false
        defer { if !released { _ = CaptureCloseAuthority.shared.releaseExisting(lease) } }
        if cancelled() { throw CancellationError() }
        try lease.requireExactLeaf(cancelled: cancelled)
        guard lease.isCurrent else { throw ClosedCaptureLease.Failure() }
        let result = try operation(lease)
        if cancelled() { throw CancellationError() }
        try lease.requireExactLeaf(cancelled: cancelled)
        let validAtRelease = CaptureCloseAuthority.shared.releaseExisting(lease)
        released = true
        guard validAtRelease else { throw ClosedCaptureLease.Failure() }
        return result
    }

    /// Async read-only existing-file scope. The slot and descriptor remain
    /// associated across suspension, but no authority/descriptor lock is
    /// held across await. Cancelling the enclosing Task retires the scope
    /// even if an awaited operation takes time to observe cancellation.
    /// The operation must itself be read-only; returned values are not proof
    /// of an old close, source identity, or current backup verification.
    static func withExistingCaptureReadLeaseAsync<T: Sendable>(
        filename: String,
        operation: @Sendable (ExistingCaptureReadLease) async throws -> T
    ) async throws -> T {
        let context = AsyncExistingCaptureReadContext()
        do {
            return try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                let lease = try CaptureCloseAuthority.shared.acquireExisting(filename)
                guard context.install(lease) else {
                    _ = CaptureCloseAuthority.shared.releaseExisting(lease)
                    throw CancellationError()
                }
                defer { context.retireIfOwned() }
                try Task.checkCancellation()
                guard !context.isCancelled else { throw CancellationError() }
                try lease.requireExactLeaf(cancelled: { Task.isCancelled || context.isCancelled })
                guard lease.isCurrent else {
                    if context.isCancelled || Task.isCancelled { throw CancellationError() }
                    throw ClosedCaptureLease.Failure()
                }
                let result: T
                do {
                    result = try await operation(lease)
                } catch {
                    if context.isCancelled || Task.isCancelled { throw CancellationError() }
                    throw error
                }
                try Task.checkCancellation()
                guard !context.isCancelled else { throw CancellationError() }
                try lease.requireExactLeaf(cancelled: { Task.isCancelled || context.isCancelled })
                let validAtRelease = context.finish(lease)
                if context.isCancelled || Task.isCancelled { throw CancellationError() }
                guard validAtRelease else { throw ClosedCaptureLease.Failure() }
                return result
            }, onCancel: {
                context.cancelAndRetire()
            })
        } catch {
            if context.isCancelled || Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func markWriteFailed() {
        stateLock.lock()
        writeFailed = true
        stateLock.unlock()
    }

    private var elapsed: Double {
        ((ProcessInfo.processInfo.systemUptime - started) * 10_000).rounded() / 10_000
    }

    private func appendJSON(_ object: [String: Any]) throws {
        buffer.append(try JSONSerialization.data(withJSONObject: object))
        buffer.append(0x0A)
    }

    private func durableFileCheckpoint() -> FileCheckpoint? {
        guard let attributes = try? diskOperations.attributes(url),
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0,
              let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970,
              modified.isFinite, modified > 0 else { return nil }
        return (url, size, modified)
    }

    private func writeBuffer() throws {
        guard !buffer.isEmpty else { return }
        try diskOperations.write(handle, buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    private static func hex<Bytes: Collection>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            result.append(hexDigits[Int(byte >> 4)])
            result.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: result, as: UTF8.self)
    }
}


/// Internal ephemeral evidence types; no serialization or source attribution.
struct ClosedCaptureReceipt: Equatable {
    fileprivate let path: String
    fileprivate let key: String
    fileprivate let generation: UUID
    fileprivate let stamp: CaptureCloseAuthority.Stamp
}

struct ClosedCaptureLease {
    fileprivate let receipt: ClosedCaptureReceipt
    fileprivate let token: UUID
    /// Use this canonical path for a later file-identity/content check, not
    /// an independently supplied URL whose parent could resolve differently.
    var fileURL: URL { URL(fileURLWithPath: receipt.path) }
    var isCurrent: Bool { CaptureCloseAuthority.shared.valid(self) }

    struct Failure: LocalizedError {
        var errorDescription: String? { "Stable closed capture evidence is unavailable. Original data is unchanged." }
    }
}

/// Separate ephemeral proof of a *new* read-only observation. No claim
/// that the previous process completed or fsynced this file.
struct ExistingCaptureReadProof: Equatable, Sendable {
    fileprivate let token: UUID
    fileprivate let rootGeneration: UUID
    fileprivate let exactName: Data
    fileprivate let stamp: CaptureCloseAuthority.Stamp
    let bytes: Int64
    let observedPrefixBytes: Int64
    let sha256: String
    let prefixSha256: String?
}
// All descriptor/read state is protected by descriptorLock; root descriptor
// state and path slot use their respective locks; remaining fields immutable.
final class ExistingCaptureReadLease: @unchecked Sendable {
    fileprivate let root: CaptureCloseAuthority.ExistingRoot
    fileprivate let filename: String, key: String
    fileprivate let token: UUID
    // Scope owns this descriptor, not the lifetime of an escaped Swift object.
    // Lock only individual POSIX calls/state transitions, never callbacks or
    // full digest work. This prevents read-after-close descriptor reuse.
    private let descriptorLock = NSLock()
    private var descriptor: Int32?
    private var reading = false
    fileprivate let stamp: CaptureCloseAuthority.Stamp
    fileprivate init(root: CaptureCloseAuthority.ExistingRoot, filename: String, key: String,
                     token: UUID, fd: Int32, stamp: CaptureCloseAuthority.Stamp) {
        self.root = root; self.filename = filename; self.key = key
        self.token = token; self.descriptor = fd; self.stamp = stamp
    }
    deinit { _ = retireDescriptor() }
    fileprivate func retireDescriptor() -> Bool {
        descriptorLock.lock(); defer { descriptorLock.unlock() }
        guard let fd = descriptor else { return true }
        // Never double-close on an uncertain close result: fd may be reused.
        descriptor = nil
        return close(fd) == 0
    }
    fileprivate func descriptorStamp() -> CaptureCloseAuthority.Stamp? {
        descriptorLock.lock(); defer { descriptorLock.unlock() }
        guard let fd = descriptor else { return nil }
        return CaptureCloseAuthority.Stamp.descriptor(fd)
    }
    private func beginRead() -> Bool {
        descriptorLock.lock(); defer { descriptorLock.unlock() }
        guard descriptor != nil, !reading else { return false }
        reading = true
        return true
    }
    private func endRead() {
        descriptorLock.lock(); reading = false; descriptorLock.unlock()
    }
    private func readChunk(_ buffer: UnsafeMutableRawBufferPointer, count: Int, offset: Int64) -> Int {
        descriptorLock.lock(); defer { descriptorLock.unlock() }
        guard let fd = descriptor, reading else { return -1 }
        return pread(fd, buffer.baseAddress, count, off_t(offset))
    }
    var isCurrent: Bool { CaptureCloseAuthority.shared.validExisting(self) }
    /// Check exact basename once at each caller boundary; unrelated normal
    /// file creation does not invalidate the pinned root identity.
    fileprivate func requireExactLeaf(cancelled: () -> Bool = { false }) throws {
        // Do not execute caller-controlled code while any scan descriptor
        // is live. A concurrent scope retirement can safely invalidate the
        // bounded scan without ever using a retired root descriptor.
        if cancelled() { throw CancellationError() }
        let scan = root.openScan()
        guard scan >= 0 else { throw ClosedCaptureLease.Failure() }
        guard let stream = fdopendir(scan) else { close(scan); throw ClosedCaptureLease.Failure() }
        defer { closedir(stream) }
        let key = filename.lowercased()
        var seen = 0, matched = 0
        while true {
            if seen.isMultiple(of: 256), !isCurrent { throw ClosedCaptureLease.Failure() }
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ClosedCaptureLease.Failure() }
                break
            }
            let bytes = withUnsafeBytes(of: &entry.pointee.d_name) { Data($0.prefix(while: { $0 != 0 })) }
            // Narrow initial scope: ASCII filename census prevents unproven
            // Unicode/case aliases on differing filesystems.
            guard seen < 100_002, bytes.count <= 255, bytes.allSatisfy({ (33...126).contains($0) }),
                  let observed = String(data: bytes, encoding: .utf8) else { throw ClosedCaptureLease.Failure() }
            seen += 1
            if observed.lowercased() == key {
                matched += 1
                guard matched == 1, bytes == Data(filename.utf8) else { throw ClosedCaptureLease.Failure() }
            }
        }
        guard matched == 1 else { throw ClosedCaptureLease.Failure() }
    }
    /// Emits only digests and actual observed byte counts, never raw data.
    /// Two observations must be compared within the same still-current lease
    /// by a future independently verified eligibility caller.
    func readProof(prefixBytes: Int64, cancelled: () -> Bool = { false }) throws -> ExistingCaptureReadProof {
        guard isCurrent, prefixBytes >= 0, prefixBytes <= stamp.bytes, beginRead() else { throw ClosedCaptureLease.Failure() }
        defer { endRead() }
        try requireExactLeaf(cancelled: cancelled)
        var full = SHA256(), prefix = SHA256()
        var offset: Int64 = 0, observedPrefix: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while offset < stamp.bytes {
            if cancelled() { throw CancellationError() }
            let end = offset < prefixBytes ? prefixBytes : stamp.bytes
            let count = Int(min(Int64(buffer.count), end - offset))
            guard count > 0 else { throw ClosedCaptureLease.Failure() }
            let n = buffer.withUnsafeMutableBytes { readChunk($0, count: count, offset: offset) }
            guard n > 0, n <= count else { throw ClosedCaptureLease.Failure() }
            let piece = Data(buffer.prefix(n))
            full.update(data: piece)
            if offset < prefixBytes { prefix.update(data: piece); observedPrefix += Int64(n) }
            offset += Int64(n)
        }
        if cancelled() { throw CancellationError() }
        try requireExactLeaf(cancelled: cancelled)
        guard observedPrefix == prefixBytes, isCurrent else { throw ClosedCaptureLease.Failure() }
        func hex<S: Sequence>(_ digest: S) -> String where S.Element == UInt8 { digest.map { String(format: "%02x", $0) }.joined() }
        return ExistingCaptureReadProof(token: token, rootGeneration: root.generation,
            exactName: Data(filename.utf8), stamp: stamp, bytes: offset, observedPrefixBytes: observedPrefix,
            sha256: hex(full.finalize()), prefixSha256: observedPrefix > 0 ? hex(prefix.finalize()) : nil)
    }
    /// Bind this process-local leaf to the actual archive writer's normal
    /// capture directory, not merely another directory with matching bytes.
    func bindsCaptureDirectory(_ directory: URL) -> Bool {
        directory.isFileURL && Data(directory.standardizedFileURL.resolvingSymlinksInPath().path.utf8)==Data(root.path.utf8) && isCurrent
    }
    func bindingsMatch(_ proof: ExistingCaptureReadProof) -> Bool {
        proof.token == token && proof.rootGeneration == root.generation &&
        proof.exactName == Data(filename.utf8) && proof.stamp == stamp && isCurrent
    }
}

/// Sole async scope owner. Only takes/removes a lease under its own short
/// lock. Authority release is outside this lock, never a caller callback.
fileprivate final class AsyncExistingCaptureReadContext: @unchecked Sendable {
    private let lock = NSLock()
    private var lease: ExistingCaptureReadLease?
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }
    func install(_ value: ExistingCaptureReadLease) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, lease == nil else { return false }
        lease = value
        return true
    }
    func cancelAndRetire() {
        lock.lock()
        cancelled = true
        let owned = lease
        lease = nil
        lock.unlock()
        if let owned { _ = CaptureCloseAuthority.shared.releaseExisting(owned) }
    }
    func retireIfOwned() {
        lock.lock()
        let owned = lease
        lease = nil
        lock.unlock()
        if let owned { _ = CaptureCloseAuthority.shared.releaseExisting(owned) }
    }
    func finish(_ value: ExistingCaptureReadLease) -> Bool {
        lock.lock()
        let owned = !cancelled && lease === value ? lease : nil
        if owned != nil { lease = nil }
        lock.unlock()
        guard let owned else { return false }
        return CaptureCloseAuthority.shared.releaseExisting(owned)
    }
}

/// Bounded in-process per-path generation authority. Claims are short locked
/// bookkeeping only; neither disk writes nor long caller work holds this lock.
/// Old closed receipts may be evicted (fail closed). If only active/uncertain
/// slots remain at the limit, disable proof this process instead of accumulating
/// unbounded state or denying otherwise unrelated ordinary capture creation.
fileprivate final class CaptureCloseAuthority {
    static let shared = CaptureCloseAuthority()
    private let maximumSlots = 8192
    private let lock = NSLock()
    private var slots: [String: Slot] = [:]
    private var proofDisabled = false
    private var writerAdmissionSeen = false
    private var startupRestore: UUID?
    private var existingRoot: ExistingRoot?
    private var startupCompleted = false

    struct Registration { let path: String; let key: String; let generation: UUID }
    enum Begin { case denied, untracked, tracked(Registration) }
    private enum Slot {
        case active(UUID), uncertain(UUID), closed(ClosedCaptureReceipt)
        case leased(ClosedCaptureReceipt, UUID, Bool)
        case existingRead(UUID, Bool)
    }

    final class ExistingRoot {
        private let descriptorLock = NSLock()
        private var descriptor: Int32?
        let path: String, generation: UUID
        let device: UInt64, inode: UInt64
        init?(_ url: URL) {
            guard url.isFileURL else { return nil }
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var statValue = stat()
            guard fstat(fd, &statValue) == 0, (statValue.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
                close(fd); return nil
            }
            self.descriptor = fd
            path = url.standardizedFileURL.resolvingSymlinksInPath().path
            generation = UUID()
            device = UInt64(truncatingIfNeeded: statValue.st_dev); inode = UInt64(truncatingIfNeeded: statValue.st_ino)
            if !matchesPath() { _ = retireDescriptor(); return nil }
        }
        deinit { _ = retireDescriptor() }
        func retireDescriptor() -> Bool {
            descriptorLock.lock(); defer { descriptorLock.unlock() }
            guard let fd = descriptor else { return true }
            descriptor = nil
            return close(fd) == 0
        }
        func openScan() -> Int32 {
            descriptorLock.lock(); defer { descriptorLock.unlock() }
            guard let fd = descriptor else { return -1 }
            return openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        func openLeaf(_ name: String) -> Int32 {
            descriptorLock.lock(); defer { descriptorLock.unlock() }
            guard let fd = descriptor else { return -1 }
            return openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        func matchesPath() -> Bool {
            descriptorLock.lock(); defer { descriptorLock.unlock() }
            guard let fd = descriptor else { return false }
            var pathValue = stat(), observed = stat()
            guard lstat(path, &pathValue) == 0, fstat(fd, &observed) == 0 else { return false }
            return [pathValue, observed].allSatisfy {
                ($0.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
                && UInt64(truncatingIfNeeded: $0.st_dev) == device
                && UInt64(truncatingIfNeeded: $0.st_ino) == inode
            }
        }
        func leaf(_ name: String) -> Stamp? {
            descriptorLock.lock(); defer { descriptorLock.unlock() }
            guard let fd = descriptor else { return nil }
            var value = stat()
            guard fstatat(fd, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            return Stamp(value)
        }
    }

    struct Stamp: Equatable, Sendable {
        let device: UInt64, inode: UInt64, bytes: Int64
        let modifiedSeconds: Int64, modifiedNanos: Int64
        let changedSeconds: Int64, changedNanos: Int64
        fileprivate init?(_ value: stat) {
            guard (value.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), value.st_nlink == 1,
                  let device = UInt64(exactly: value.st_dev), let inode = UInt64(exactly: value.st_ino),
                  let bytes = Int64(exactly: value.st_size), bytes >= 0 else { return nil }
            self.device = device; self.inode = inode; self.bytes = bytes
            #if canImport(Darwin)
            modifiedSeconds = Int64(value.st_mtimespec.tv_sec); modifiedNanos = Int64(value.st_mtimespec.tv_nsec)
            changedSeconds = Int64(value.st_ctimespec.tv_sec); changedNanos = Int64(value.st_ctimespec.tv_nsec)
            #else
            modifiedSeconds = Int64(value.st_mtim.tv_sec); modifiedNanos = Int64(value.st_mtim.tv_nsec)
            changedSeconds = Int64(value.st_ctim.tv_sec); changedNanos = Int64(value.st_ctim.tv_nsec)
            #endif
        }
        static func descriptor(_ fd: Int32) -> Stamp? {
            var value = stat()
            guard fstat(fd, &value) == 0 else { return nil }
            return Stamp(value)
        }
        static func path(_ url: URL) -> Stamp? {
            var value = stat()
            guard lstat(url.path, &value) == 0 else { return nil }
            return Stamp(value)
        }
        func sameObject(as other: Stamp) -> Bool { device == other.device && inode == other.inode }
    }

    private static func key(_ url: URL) -> String? {
        guard url.isFileURL, !url.lastPathComponent.isEmpty else { return nil }
        // Resolve the parent only; a final symbolic link never counts as the
        // original regular file because Stamp.path uses lstat.
        return url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).path
    }

    private static func slotKey(_ path: String) -> String {
        // Conservatively identify case/normalization aliases on Apple volumes.
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    func begin(_ url: URL) -> Begin {
        let path = Self.key(url)
        lock.lock(); defer { lock.unlock() }
        // Startup restore is exclusive of new capture writers, including
        // untracked admission. There is no change outside this startup slot.
        guard startupRestore == nil else { return .denied }
        writerAdmissionSeen = true
        guard let path else { proofDisabled = true; return .untracked }
        let key = Self.slotKey(path)
        if let old = slots[key] {
            switch old {
            case .active, .uncertain, .leased, .existingRead: return .denied
            case .closed: slots.removeValue(forKey: key)
            }
        }
        // A unique generated capture path is normally absent. Do not let a
        // pre-existing symbolic/hard link create a second writer for leased
        // bytes under another path. No change for ordinary fresh names.
        var existing = stat()
        if lstat(url.path, &existing) == 0 {
            guard (existing.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), existing.st_nlink == 1 else { return .denied }
        } else if errno != ENOENT && errno != ENOTDIR {
            return .denied
        }
        guard !proofDisabled else { return .untracked }
        if slots.count >= maximumSlots {
            if let old = slots.first(where: { _, entry in if case .closed = entry { return true }; return false }) {
                slots.removeValue(forKey: old.key)
            } else {
                proofDisabled = true
                return .untracked
            }
        }
        let generation = UUID()
        slots[key] = .active(generation)
        return .tracked(Registration(path: path, key: key, generation: generation))
    }

    func beginStartupRestore() throws -> UUID {
        lock.lock(); defer { lock.unlock() }
        guard startupRestore == nil, !slots.values.contains(where: {
            switch $0 { case .existingRead, .leased: return true; default: return false }
        }) else { throw ClosedCaptureLease.Failure() }
        // The process-owned root is retired with its authority, even if
        // former read lease objects are still retained by a caller.
        if let existingRoot, !existingRoot.retireDescriptor() { proofDisabled = true }
        existingRoot = nil
        let token = UUID()
        startupRestore = token
        return token
    }

    func requireStartupRestoreWriterExclusion(_ token: UUID, captureRoot: URL) throws {
        guard let path = Self.key(captureRoot) else { throw ClosedCaptureLease.Failure() }
        let prefix = Self.slotKey(path) + "/"
        lock.lock(); defer { lock.unlock() }
        guard startupRestore == token, !proofDisabled, !slots.contains(where: { key, value in
            guard key.hasPrefix(prefix) else { return false }
            switch value { case .active, .uncertain, .existingRead, .leased: return true; case .closed: return false }
        }) else { throw ClosedCaptureLease.Failure() }
    }

    func finishStartupRestore(_ token: UUID, root: URL?) {
        lock.lock(); defer { lock.unlock() }
        guard startupRestore == token else { return }
        startupRestore = nil
        defer { startupCompleted = true }
        // One startup boundary only. No rebootstrap after a writer admission,
        // interrupted/failed startup, or previously completed startup.
        guard !startupCompleted, !writerAdmissionSeen, !proofDisabled, let root else { return }
        existingRoot = ExistingRoot(root)
    }

    private static func supportedOldName(_ name: String) -> Bool {
        let pattern = "^capture-[0-9]{8}-[0-9]{6}-[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}\\.(jsonl|strapcap)$"
        guard let match = name.range(of: pattern, options: .regularExpression) else { return false }
        return match == name.startIndex..<name.endIndex
    }
    func acquireExisting(_ filename: String) throws -> ExistingCaptureReadLease {
        guard Self.supportedOldName(filename) else { throw ClosedCaptureLease.Failure() }
        lock.lock(); defer { lock.unlock() }
        guard !proofDisabled, startupRestore == nil, let root = existingRoot, root.matchesPath() else {
            throw ClosedCaptureLease.Failure()
        }
        let path = URL(fileURLWithPath: root.path).appendingPathComponent(filename).path
        let key = Self.slotKey(path)
        // Current writer receipts remain distinct; no prior close invented.
        guard slots[key] == nil, slots.count < maximumSlots else { throw ClosedCaptureLease.Failure() }
        let token = UUID()
        slots[key] = .existingRead(token, true)
        let fd = root.openLeaf(filename)
        guard fd >= 0 else {
            slots.removeValue(forKey: key); throw ClosedCaptureLease.Failure()
        }
        guard let stamp = Stamp.descriptor(fd), stamp.bytes > 0, stamp.device == root.device,
              root.leaf(filename) == stamp, root.matchesPath() else {
            close(fd);slots.removeValue(forKey: key);throw ClosedCaptureLease.Failure()
        }
        return ExistingCaptureReadLease(root: root, filename: filename, key: key, token: token, fd: fd, stamp: stamp)
    }
    private func stableExisting(_ lease: ExistingCaptureReadLease) -> Bool {
        !proofDisabled && startupRestore == nil && existingRoot === lease.root &&
        lease.root.matchesPath() && lease.root.leaf(lease.filename) == lease.stamp &&
        lease.descriptorStamp() == lease.stamp
    }
    func validExisting(_ lease: ExistingCaptureReadLease) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard case .existingRead(let token, let valid) = slots[lease.key],
              token == lease.token, valid else { return false }
        guard stableExisting(lease) else {
            slots[lease.key] = .existingRead(token, false); return false
        }
        return true
    }
    func releaseExisting(_ lease: ExistingCaptureReadLease) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard case .existingRead(let token, let valid) = slots[lease.key], token == lease.token else {
            // No lingering authority; only this lease can retire its descriptor.
            if !lease.retireDescriptor() { proofDisabled = true }
            return false
        }
        let result = valid && stableExisting(lease)
        // Retire while this slot still excludes writers. Any concurrent pread
        // holds only the descriptor lock for that syscall; no caller callback
        // holds it. Escaped operations cannot access a reused descriptor.
        let closed = lease.retireDescriptor()
        if !closed { proofDisabled = true }
        slots.removeValue(forKey: lease.key)
        return result && closed
    }

    func failedOpen(_ registration: Registration) {
        lock.lock(); defer { lock.unlock() }
        if case .active(let generation) = slots[registration.key], generation == registration.generation {
            slots.removeValue(forKey: registration.key)
        }
    }

    func failedClose(_ registration: Registration) {
        lock.lock(); defer { lock.unlock() }
        if case .active(let generation) = slots[registration.key], generation == registration.generation {
            // Failed/unproven resource close is not safe to reopen or lease.
            slots[registration.key] = .uncertain(generation)
        }
    }

    func finished(_ registration: Registration, stamp: Stamp) {
        lock.lock(); defer { lock.unlock() }
        guard case .active(let generation) = slots[registration.key], generation == registration.generation else { return }
        guard !proofDisabled, Stamp.path(URL(fileURLWithPath: registration.path)) == stamp else {
            slots[registration.key] = .uncertain(generation)
            return
        }
        slots[registration.key] = .closed(ClosedCaptureReceipt(path: registration.path, key: registration.key, generation: generation, stamp: stamp))
    }

    func receipt(for url: URL) -> ClosedCaptureReceipt? {
        guard let path = Self.key(url) else { return nil }
        let key = Self.slotKey(path)
        lock.lock(); defer { lock.unlock() }
        guard !proofDisabled, case .closed(let receipt) = slots[key] else { return nil }
        guard Stamp.path(URL(fileURLWithPath: receipt.path)) == receipt.stamp else {
            slots.removeValue(forKey: key)
            return nil
        }
        // On a case-sensitive volume another physical file might share the
        // conservative key; do not return the first writer's authority for it.
        guard Stamp.path(URL(fileURLWithPath: path)) == receipt.stamp else { return nil }
        return receipt
    }

    func acquire(_ receipt: ClosedCaptureReceipt) throws -> ClosedCaptureLease {
        lock.lock(); defer { lock.unlock() }
        guard !proofDisabled, case .closed(let current) = slots[receipt.key], current == receipt else {
            throw ClosedCaptureLease.Failure()
        }
        guard Stamp.path(URL(fileURLWithPath: receipt.path)) == receipt.stamp else {
            slots.removeValue(forKey: receipt.key)
            throw ClosedCaptureLease.Failure()
        }
        let nonce = UUID()
        slots[receipt.key] = .leased(receipt, nonce, true)
        return ClosedCaptureLease(receipt: receipt, token: nonce)
    }

    func valid(_ lease: ClosedCaptureLease) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let receipt = lease.receipt
        guard case .leased(let current, let nonce, let stillValid) = slots[receipt.key],
              current == receipt, nonce == lease.token, stillValid else { return false }
        guard !proofDisabled, Stamp.path(URL(fileURLWithPath: receipt.path)) == receipt.stamp else {
            // Invalidate without releasing the path: even then, a same-path
            // new writer cannot start until the original lease exits.
            slots[receipt.key] = .leased(receipt, nonce, false)
            return false
        }
        return true
    }

    func release(_ lease: ClosedCaptureLease) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let receipt = lease.receipt
        guard case .leased(let current, let nonce, let stillValid) = slots[receipt.key],
              current == receipt, nonce == lease.token else { return false }
        if !proofDisabled, stillValid, Stamp.path(URL(fileURLWithPath: receipt.path)) == receipt.stamp {
            slots[receipt.key] = .closed(receipt)
            return true
        }
        slots.removeValue(forKey: receipt.key)
        return false
    }
}


/// Local-only diagnostic spool for notifications received outside history and
/// explicitly armed research captures. The caller serializes access on the
/// BandLink callback queue. No commands, decoding or history ACKs are issued.
final class PassiveLiveWireCapture {
    enum Admission: String, Equatable {
        case admitted
        case archiveQuota = "archive_quota"
        case storageUnavailable = "storage_unavailable"
        case invalidNotification = "invalid_notification"
    }

    private let archiveLimitBytes: Int
    private var reservedBytes: Int?
    private var blocked: Admission?
    private var writer: CaptureWriter?
    private var source: String?
    private var lastFlush: TimeInterval = 0
    private var flushPending = false
    private var onCheckpoint: ((URL, Int64, Double) -> Void)?

    var hasOpenWriter: Bool { writer != nil }

    // Do not evict evidence silently. On exhaustion stop admitting notifications
    // and report the gap. The reservation includes compact-record framing and
    // accepted but not yet flushed bytes, across segment changes in this process.
    init(archiveLimitBytes: Int = 256 * 1024 * 1024) {
        self.archiveLimitBytes = max(0, archiveLimitBytes)
    }

    func record(_ bytes: Data, channel: String, source: String, directory: URL,
                onOpen: (URL) -> Void = { _ in },
                onCheckpoint: ((URL, Int64, Double) -> Void)? = nil,
                onFlushFailure: @escaping () -> Void = {}) -> Admission {
        guard !bytes.isEmpty, !channel.isEmpty, !source.isEmpty,
              bytes.count <= CaptureRecord.maxPayloadBytes,
              channel.utf8.count <= CaptureRecord.maxChannelBytes else {
            return .invalidNotification
        }
        if self.source != source { close() }
        if let blocked { return blocked }
        if reservedBytes == nil {
            do {
                let manager = FileManager.default
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                let files = try manager.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                var used = 0
                for file in files {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard values.isSymbolicLink != true else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    guard values.isRegularFile == true else { continue }
                    guard let size = values.fileSize, size >= 0 else { throw CocoaError(.fileReadUnknown) }
                    used += min(size, archiveLimitBytes - used)
                }
                reservedBytes = used
            } catch {
                blocked = .storageUnavailable
                return .storageUnavailable
            }
        }
        // Compact format: 16-byte record header + 4-byte CRC, plus channel and
        // payload. Reserve the file header once per segment.
        let cost = bytes.count + channel.utf8.count + 20
        let headerCost = writer == nil ? CaptureRecord.fileHeader.count : 0
        guard let used = reservedBytes, cost + headerCost <= archiveLimitBytes - used else {
            blocked = .archiveQuota
            close()
            return .archiveQuota
        }
        if writer == nil {
            guard let opened = CaptureWriter(directory: directory, prefix: "live-wire",
                                             queueBudgetBytes: 4 * 1024 * 1024, format: .compact) else {
                blocked = .storageUnavailable
                return .storageUnavailable
            }
            writer = opened
            self.source = source
            self.onCheckpoint = onCheckpoint
            reservedBytes = used + headerCost
            lastFlush = ProcessInfo.processInfo.systemUptime
            onOpen(opened.url)
        } else if let onCheckpoint {
            self.onCheckpoint = onCheckpoint
        }
        guard let writer, writer.acceptsWrites else {
            blocked = .storageUnavailable
            close()
            return .storageUnavailable
        }
        // Keep a conservative reservation even if the asynchronous disk write fails.
        reservedBytes = used + headerCost + cost
        writer.chunk(bytes, uuid: channel)
        guard writer.acceptsWrites else {
            blocked = .storageUnavailable
            close()
            return .storageUnavailable
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !flushPending, now - lastFlush >= 15 {
            flushPending = true
            lastFlush = now
            writer.flushCheckpointToDisk { [weak self, weak writer] metadata in
                guard let self, let writer, self.writer === writer else { return }
                self.flushPending = false
                guard let metadata else {
                    self.blocked = .storageUnavailable
                    // Do not replace an earlier checkpoint after a failed fence/stat.
                    self.onCheckpoint = nil
                    self.close()
                    onFlushFailure()
                    return
                }
                self.onCheckpoint?(metadata.url, metadata.size, metadata.modified)
            }
        }
        // Admission is not a claim of fsync durability.
        return .admitted
    }

    func flushToDisk(completion: @escaping (Bool) -> Void) {
        guard let writer else {
            completion(true)
            return
        }
        writer.flushToDisk(completion: completion)
    }

    func close() {
        let checkpoint = onCheckpoint
        writer?.close(completion: checkpoint)
        writer = nil
        source = nil
        onCheckpoint = nil
        flushPending = false
        lastFlush = 0
    }

    deinit { close() }
}

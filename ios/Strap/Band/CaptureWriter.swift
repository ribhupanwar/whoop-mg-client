import Foundation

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
    }

    typealias FileCheckpoint = (url: URL, size: Int64, modified: Double)

    let url: URL
    private let format: Format
    private let handle: FileHandle
    private let diskOperations: DiskOperations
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
            "\(prefix)-\(formatter.string(from: Date()))-\(UUID().uuidString).\(ext)"
        )
        guard manager.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.url = url
        self.handle = handle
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
                    do { try handle.close() }
                    catch {
                        diskHealthy = false
                        markWriteFailed()
                    }
                    // isClosed is already true; check failure/overload independently.
                    stateLock.lock()
                    let eligible = diskHealthy && !writeFailed && !queueOverloaded
                    stateLock.unlock()
                    if let completion, eligible, let checkpoint = durableFileCheckpoint() {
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

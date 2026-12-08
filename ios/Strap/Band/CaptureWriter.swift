import Foundation

/// Writes the same JSONL the Python session driver writes, so a capture pulled
/// off the phone decodes with `decode.py` unchanged: raw notification chunks
/// plus one reassembled frame per record.
final class CaptureWriter {
    let url: URL

    private let handle: FileHandle
    private let started = Date()
    private let queue = DispatchQueue(label: "com.ribhupanwar.strap.capture")
    private let stateLock = NSLock()
    private var isClosed = false
    private var writeFailed = false
    private var queueOverloaded = false
    private var queuedBytes = 0
    private var queuedRecords = 0
    private let queueBudgetBytes: Int
    private static let queueRecordLimit = 32_768
    private var buffer = Data()
    private static let bufferLimit = 256 * 1024
    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// Non-blocking snapshot indicating whether the writer can still accept
    /// queued records (false after `close()` or an I/O write error).
    var acceptsWrites: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !isClosed && !writeFailed && !queueOverloaded
    }

    init?(directory: URL? = nil, prefix: String = "capture", queueBudgetBytes: Int = 16 * 1024 * 1024) {
        self.queueBudgetBytes = max(1, queueBudgetBytes)
        let manager = FileManager.default
        guard let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return nil }
        let directory = directory ?? documents.appendingPathComponent("captures", isDirectory: true)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = directory.appendingPathComponent(
            "\(prefix)-\(formatter.string(from: Date()))-\(UUID().uuidString).jsonl"
        )
        guard manager.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.url = url
        self.handle = handle
    }

    /// Share this writer-local time with the notification's frame mirrors.
    @discardableResult
    func chunk(_ chunk: Data, uuid: String) -> Double {
        let time = elapsed
        enqueue(cost: chunk.count + uuid.utf8.count + 256) {
            self.record(["t": time, "uuid": uuid, "chunk": Self.hex([UInt8](chunk))])
        }
        return time
    }

    func frame(_ inner: [UInt8], uuid: String, notificationTime: Double? = nil) {
        let time = notificationTime ?? elapsed
        enqueue(cost: inner.count + uuid.utf8.count + 256) {
            let frame: [String: Any] = [
                "t": time,
                "uuid": uuid,
                "packet_type": inner.first.map { Int($0) } ?? NSNull(),
                "seq": inner.count > 1 ? Int(inner[1]) : NSNull(),
                "opcode": inner.count > 2 ? Int(inner[2]) : NSNull(),
                "len": inner.count,
                "inner": Self.hex(inner)
            ]
            self.record(["frame": frame])
        }
    }

    /// Write an anonymized protocol/capture marker row (never identifying data).
    func marker(_ label: String, metadata: [String: Any] = [:]) {
        let time = elapsed
        // Markers are rare; serialize metadata once to charge its actual size.
        guard let encoded = try? JSONSerialization.data(withJSONObject: metadata) else {
            stateLock.lock(); queueOverloaded = true; stateLock.unlock(); return
        }
        enqueue(cost: encoded.count + label.utf8.count + 256) {
            var payload: [String: Any] = ["t": time, "marker": label]
            for (k, v) in metadata where k != "t" && k != "marker" {
                payload[k] = v
            }
            self.record(payload)
        }
    }

    /// Bound queued payload bytes and closure count. Fail closed for the rest
    /// of this capture on overload: accepted writes still drain to disk, but
    /// no later flush may authorize a trim ACK. The band retains unacked data.
    private func enqueue(cost: Int, _ work: @escaping () -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed, !writeFailed, !queueOverloaded else { return }
        guard cost >= 0, cost <= queueBudgetBytes - queuedBytes,
              queuedRecords < Self.queueRecordLimit else {
            queueOverloaded = true
            return
        }
        queuedBytes += cost
        queuedRecords += 1
        queue.async {
            defer {
                self.stateLock.lock()
                self.queuedBytes -= cost
                self.queuedRecords -= 1
                self.stateLock.unlock()
            }
            work()
        }
    }

    private var diskFailed: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return writeFailed
    }

    /// Drain queued writes and sync the raw capture before acknowledging a
    /// HISTORY_END trim cursor. A failed sync must not release strap history.
    func flushToDisk(completion: @escaping (Bool) -> Void) {
        stateLock.lock()
        queue.async {
            var saved = false
            if self.acceptsWrites {
                do {
                    try self.writeBuffer()
                    try self.handle.synchronize()
                    // A later overload may conservatively invalidate this flush.
                    saved = self.acceptsWrites
                } catch {
                    self.stateLock.lock()
                    self.writeFailed = true
                    self.stateLock.unlock()
                }
            }
            let result = saved
            DispatchQueue.main.async { completion(result) }
        }
        stateLock.unlock()
    }

    func close(onDurablyClosed: ((URL) -> Void)? = nil) {
        stateLock.lock()
        guard !isClosed else { stateLock.unlock(); return }
        isClosed = true
        queue.async {
            if !self.diskFailed {
                do {
                    try self.writeBuffer()
                    try self.handle.synchronize()
                } catch {
                    self.stateLock.lock()
                    self.writeFailed = true
                    self.stateLock.unlock()
                }
            }
            try? self.handle.close()
            if !self.diskFailed { onDurablyClosed?(self.url) }
        }
        stateLock.unlock()
    }

    private var elapsed: Double {
        (Date().timeIntervalSince(started) * 10_000).rounded() / 10_000
    }

    private func record(_ object: [String: Any]) {
        // Only the serial writer touches encoding, the buffer or the file.
        // BLE callbacks enqueue raw values and return immediately.
        guard !diskFailed else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: object)
            buffer.append(data)
            buffer.append(0x0A)
            if buffer.count >= Self.bufferLimit { try writeBuffer() }
        } catch {
            stateLock.lock()
            writeFailed = true
            stateLock.unlock()
        }
    }

    private func writeBuffer() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        let digits = hexDigits
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: result, as: UTF8.self)
    }
}

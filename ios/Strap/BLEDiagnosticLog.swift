import Foundation

final class BLEDiagnosticLog {
    static let shared = BLEDiagnosticLog()

    private let queue = DispatchQueue(label: "ble.diag", qos: .utility, autoreleaseFrequency: .workItem)
    private let backlogLock = NSLock()
    private var pendingLines = 0
    private var omittedLines = 0
    private static let maximumPendingLines = 2048
    private let maxBytes: Int
    private let url: URL
    private let backupURL: URL
    private var cachedHandle: FileHandle?
    private var currentBytes: Int = 0
    private lazy var formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private convenience init() {
        let manager = FileManager.default
        let docs = manager.urls(for: .documentDirectory, in: .userDomainMask).first ?? manager.temporaryDirectory
        self.init(url: docs.appendingPathComponent("ble-diagnostics.log"), maxBytes: 1_000_000)
    }

    /// Testable initializer with explicit file path and rotation threshold.
    init(url: URL, maxBytes: Int = 1_000_000) {
        self.url = url
        self.backupURL = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".1")
        self.maxBytes = max(1_024, maxBytes)
        self.currentBytes = Self.fileSize(at: url)
    }

    deinit {
        try? cachedHandle?.close()
        cachedHandle = nil
    }

    func log(_ message: String) {
        backlogLock.lock()
        guard pendingLines < Self.maximumPendingLines else {
            omittedLines = min(omittedLines, Int.max - 1) + 1
            backlogLock.unlock()
            return
        }
        pendingLines += 1
        let omitted = omittedLines
        omittedLines = 0
        backlogLock.unlock()

        let timestamp = Date()
        queue.async { [self] in
            defer {
                backlogLock.lock()
                pendingLines -= 1
                backlogLock.unlock()
            }
            let time = formatter.string(from: timestamp)
            if omitted > 0 {
                appendLocked(Data("\(time) diagnostic log backlog omitted \(omitted) lines\n".utf8))
            }
            appendLocked(Data("\(time) \(message)\n".utf8))
        }
    }

    /// Ensures all queued log writes have flushed to disk (useful in shutdown and tests).
    func flushForTesting() {
        queue.sync {
            try? cachedHandle?.synchronize()
        }
    }

    func exportURL() -> URL { url }

    func rotatedBackupURL() -> URL { backupURL }

    /// A bounded diagnostics read must not race rotation or a half-written
    /// line. The production log is serialized with its writer; test/fixture
    /// directories use their own immutable files, never the live container.
    func withStableExportFiles<T>(documents: URL, _ body: ([URL]) throws -> T) rethrows -> T {
        let requested = documents.appendingPathComponent("ble-diagnostics.log")
        let rotated = documents.appendingPathComponent("ble-diagnostics.log.1")
        if requested.standardizedFileURL == url.standardizedFileURL {
            return try queue.sync { try body([backupURL, url]) }
        }
        return try body([rotated, requested])
    }

    func fileSizes() -> (primaryBytes: Int, backupBytes: Int) {
        queue.sync {
            (Self.fileSize(at: url), Self.fileSize(at: backupURL))
        }
    }

    func redact(_ value: String) -> String {
        value.count <= 4 ? "****" : String(value.prefix(2)) + "..." + String(value.suffix(2))
    }

    private func appendLocked(_ data: Data) {
        if currentBytes + data.count > maxBytes {
            rotateLocked()
        }
        do {
            let handle = try openHandleIfNeededLocked()
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            currentBytes += data.count
        } catch {
            try? cachedHandle?.close()
            cachedHandle = nil
            currentBytes = Self.fileSize(at: url)
        }
    }

    private func openHandleIfNeededLocked() throws -> FileHandle {
        if let cachedHandle, FileManager.default.fileExists(atPath: url.path) {
            return cachedHandle
        }
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
            currentBytes = 0
        }
        let handle = try FileHandle(forWritingTo: url)
        cachedHandle = handle
        return handle
    }

    private func rotateLocked() {
        try? cachedHandle?.close()
        cachedHandle = nil
        let fm = FileManager.default
        if fm.fileExists(atPath: backupURL.path) {
            try? fm.removeItem(at: backupURL)
        }
        if fm.fileExists(atPath: url.path) {
            try? fm.moveItem(at: url, to: backupURL)
        }
        currentBytes = 0
    }

    private static func fileSize(at url: URL) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.intValue
    }
}

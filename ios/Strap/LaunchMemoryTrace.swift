import Foundation

/// Best-effort, bounded cold-launch checkpoints. No sensor values, identifiers
/// from the band, preferences or user content are stored here. The previous
/// process trace survives a kill and is relayed to the existing BLE log on the
/// next launch. These checkpoints identify intervals, not individual allocations.
final class LaunchMemoryTrace {
    enum Stage: String {
        case appInitBegan, restoreCheckSucceeded, restoreCheckFailed, appInitFinished
        case storeInitBegan, storeInitFinished, rootAppeared
        case foregroundBegan, foregroundFinished
        case dailyBackupCheckBegan, dailyBackupDueCheckReturned, dailyBackupNotDueCheckReturned
    }

    static let shared = LaunchMemoryTrace(
        directory: (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("launch-memory", isDirectory: true),
        reportPrevious: { BLEDiagnosticLog.shared.log("previousLaunchMemory " + $0) })

    private let directory: URL
    private let sample: () -> UInt64?
    private let reportPrevious: (String) -> Void
    private let lock = NSLock()
    private var started = false
    private var writable = false
    private var seen: Set<String> = []
    private var lines: [String] = []
    private static let maximumTraceBytes = 8 * 1024

    init(directory: URL,
         sample: @escaping () -> UInt64? = { HistoryProcessResources.read()?.footprintBytes },
         reportPrevious: @escaping (String) -> Void = { _ in }) {
        self.directory = directory
        self.sample = sample
        self.reportPrevious = reportPrevious
    }

    private var currentURL: URL { directory.appendingPathComponent("current.log") }
    private var previousURL: URL { directory.appendingPathComponent("previous.log") }

    func record(_ stage: Stage) {
        lock.lock()
        defer { lock.unlock() }
        if !started {
            started = true
            writable = prepare()
        }
        guard writable, seen.insert(stage.rawValue).inserted else { return }
        let footprint = sample().map { String($0) } ?? "unavailable"
        let unix = Int64(Date().timeIntervalSince1970 * 1_000)
        let pid = ProcessInfo.processInfo.processIdentifier
        lines.append("unixMS=\(unix) pid=\(pid) stage=\(stage.rawValue) footprintBytes=\(footprint)")
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard data.count <= Self.maximumTraceBytes else { return }
        // Synchronous and tiny: the last completed checkpoint must not depend
        // on an asynchronous queue surviving a Jetsam termination.
        // Diagnostics are optional; failures never prevent app startup.
        try? data.write(to: currentURL, options: .atomic)
    }

    private func prepare() -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: currentURL.path) {
                if fm.fileExists(atPath: previousURL.path) { try fm.removeItem(at: previousURL) }
                try fm.moveItem(at: currentURL, to: previousURL)
                // Never load an unexpected oversized file from disk.
                if let size = try? previousURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size <= Self.maximumTraceBytes,
                   let data = try? Data(contentsOf: previousURL),
                   let report = String(data: data, encoding: .utf8) {
                    reportPrevious(report.replacingOccurrences(of: "\n", with: " | "))
                }
            }
            return true
        } catch {
            // Do not overwrite the previous process evidence on a failed rotation.
            return false
        }
    }
}

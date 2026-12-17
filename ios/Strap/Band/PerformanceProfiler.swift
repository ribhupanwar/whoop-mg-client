import Foundation
import os.signpost

/// Lightweight, lock-protected telemetry snapshot readable in both Debug and Release
/// builds so physical iPhone runs can measure history commits, cache hits, UI
/// timeline memoization, and main-thread latency without altering behavior.
struct PerformanceTelemetrySnapshot: Equatable, Sendable {
    let historyCommitCount: Int
    let lastHistoryCommitMs: Double
    let maxHistoryCommitMs: Double
    let cacheL1Hits: Int
    let cacheL2Hits: Int
    let cacheMisses: Int
    let timelineCacheHits: Int
    let timelineCacheMisses: Int
    let analysisRunCount: Int
    let lastAnalysisMs: Double
    let mainThreadStallCount: Int
    let maxMainThreadStallMs: Double
}

enum PerformanceProfiler {
#if DEBUG
    private static let log = OSLog(subsystem: "com.strap.app", category: .pointsOfInterest)
#endif
    private static let lock = NSLock()
    private static var historyCommitCount = 0
    private static var lastHistoryCommitMs = 0.0
    private static var maxHistoryCommitMs = 0.0
    private static var cacheL1Hits = 0
    private static var cacheL2Hits = 0
    private static var cacheMisses = 0
    private static var timelineCacheHits = 0
    private static var timelineCacheMisses = 0
    private static var analysisRunCount = 0
    private static var lastAnalysisMs = 0.0
    private static var mainThreadStallCount = 0
    private static var maxMainThreadStallMs = 0.0

    static func measureHistoryCommit<T>(_ operation: () throws -> T) rethrows -> T {
        let startNs = DispatchTime.now().uptimeNanoseconds
#if DEBUG
        let useSignpost = log.signpostsEnabled
        let id = useSignpost ? OSSignpostID(log: log) : .invalid
        if useSignpost { os_signpost(.begin, log: log, name: "History Commit", signpostID: id) }
        defer {
            if useSignpost { os_signpost(.end, log: log, name: "History Commit", signpostID: id) }
            recordHistoryCommitDuration(startNs: startNs)
        }
#else
        defer { recordHistoryCommitDuration(startNs: startNs) }
#endif
        return try operation()
    }

    static func recordCacheLookup(l1Hit: Bool, l2Hit: Bool) {
        lock.lock()
        if l1Hit {
            cacheL1Hits += 1
        } else if l2Hit {
            cacheL2Hits += 1
        } else {
            cacheMisses += 1
        }
        lock.unlock()
    }

    static func recordTimelineLookup(hit: Bool) {
        lock.lock()
        if hit {
            timelineCacheHits += 1
        } else {
            timelineCacheMisses += 1
        }
        lock.unlock()
    }

    static func recordAnalysisDurationMs(_ ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        lock.lock()
        analysisRunCount += 1
        lastAnalysisMs = ms
        lock.unlock()
    }

    static func recordMainThreadStallMs(_ ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        lock.lock()
        mainThreadStallCount += 1
        maxMainThreadStallMs = max(maxMainThreadStallMs, ms)
        lock.unlock()
    }

    static func snapshot() -> PerformanceTelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return PerformanceTelemetrySnapshot(
            historyCommitCount: historyCommitCount,
            lastHistoryCommitMs: lastHistoryCommitMs,
            maxHistoryCommitMs: maxHistoryCommitMs,
            cacheL1Hits: cacheL1Hits,
            cacheL2Hits: cacheL2Hits,
            cacheMisses: cacheMisses,
            timelineCacheHits: timelineCacheHits,
            timelineCacheMisses: timelineCacheMisses,
            analysisRunCount: analysisRunCount,
            lastAnalysisMs: lastAnalysisMs,
            mainThreadStallCount: mainThreadStallCount,
            maxMainThreadStallMs: maxMainThreadStallMs
        )
    }

    static func resetForTesting() {
        lock.lock()
        historyCommitCount = 0
        lastHistoryCommitMs = 0
        maxHistoryCommitMs = 0
        cacheL1Hits = 0
        cacheL2Hits = 0
        cacheMisses = 0
        timelineCacheHits = 0
        timelineCacheMisses = 0
        analysisRunCount = 0
        lastAnalysisMs = 0
        mainThreadStallCount = 0
        maxMainThreadStallMs = 0
        lock.unlock()
    }

    private static func recordHistoryCommitDuration(startNs: UInt64) {
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000.0
        lock.lock()
        historyCommitCount += 1
        lastHistoryCommitMs = elapsedMs
        maxHistoryCommitMs = max(maxHistoryCommitMs, elapsedMs)
        lock.unlock()
    }
}

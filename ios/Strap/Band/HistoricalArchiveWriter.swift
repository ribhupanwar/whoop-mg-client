import Foundation

/// Serial SQLite transactions; callbacks always arrive on main. Raw captures
/// remain a second pre-ACK recovery source. No whole-archive JSON rewrites.
final class HistoricalArchiveWriter {
    let databaseURL: URL
    private let legacyURL: URL
    private let queue = DispatchQueue(label: "strap.history.archive", qos: .userInitiated)
    private var database: HistoryDatabase?
    private var pending: [Int: V18Sample] = [:]
    private var pendingLiveRR: [String: LiveRRRecord] = [:]
    private var liveRRCount: Int?
    private var pendingLegacyLiveRR: [LiveSample]?
    private let hydrationLock = NSLock()
    private var hydrations = 0
    private var fullHydrations = 0
    private var incrementalHydrations = 0

    // Incremental window state. Touched only on `queue`.
    private var window = IncrementalHistoryWindow()
    private var windowDataVersion: Int64?
    private var changedSinceHydration = Set<Int>()
    private var changedOverflow = false
    private var incrementalSinceFull = 0
    private let changedSecondsLimit: Int
    private let fullRefreshInterval: Int

    init(url: URL, changedSecondsLimit: Int = 50_000, fullRefreshInterval: Int = 120) {
        legacyURL = url
        databaseURL = url.deletingPathExtension().appendingPathExtension("sqlite")
        self.changedSecondsLimit = max(1, changedSecondsLimit)
        self.fullRefreshInterval = max(1, fullRefreshInterval)
    }

    /// Times the analysis window was produced by this writer, full or incremental.
    /// Counters only: they carry no health data and are safe to log.
    var hydrationCount: Int {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return hydrations
    }
    /// Hydrations that decoded every row of the 72-hour window from SQLite.
    var fullHydrationCount: Int {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return fullHydrations
    }
    /// Hydrations that re-read only the seconds changed since the last one.
    var incrementalHydrationCount: Int {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        return incrementalHydrations
    }

    private func noteHydration(full: Bool) {
        hydrationLock.lock(); defer { hydrationLock.unlock() }
        hydrations += 1
        if full { fullHydrations += 1 } else { incrementalHydrations += 1 }
    }

    /// Drops the writer's copy of the analysis window, e.g. on a memory
    /// warning. The next hydrating merge performs one full read.
    func releaseWindowCache() {
        queue.async { self.invalidateWindow() }
    }

    func merge(_ incoming: [V18Sample], completion: @escaping (Result<[V18Sample], Error>) -> Void) {
        mergeReportingProgress(incoming) { result in
            completion(result.map { $0.samples })
        }
    }

    func mergeReportingProgress(_ incoming: [V18Sample],
                                completion: @escaping (Result<(samples: [V18Sample], progress: HistoryDatabase.CommitProgress), Error>) -> Void) {
        queue.async {
            let result = Result {
                let progress = try self.commit(incoming, token: nil)
                let samples = try self.hydrateWindow()
                return (samples: samples, progress: progress)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Persist without loading the analysis window, especially in background.
    func persistRecordsReportingProgress(_ incoming: [V18Sample],
        completion: @escaping (Result<HistoryDatabase.CommitProgress, Error>) -> Void) {
        queue.async {
            let result = Result { try self.commit(incoming, token: nil) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A chunk commit does not load the analysis window or launch new analysis.
    func persistChunk(_ incoming: [V18Sample], token: String,
                      completion: @escaping (Result<Int, Error>) -> Void) {
        persistChunkReportingProgress(incoming, token: token) { completion($0.map(\.changed)) }
    }

    func persistChunkReportingProgress(_ incoming: [V18Sample], token: String,
                                       completion: @escaping (Result<HistoryDatabase.CommitProgress, Error>) -> Void) {
        queue.async {
            let result = Result { try self.commit(incoming, token: token) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func samples(from start: Int, through end: Int,
                 completion: @escaping (Result<[V18Sample], Error>) -> Void) {
        queue.async {
            let result = Result { try self.open().samples(from: start, through: end) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func persistLiveRR(_ records: [LiveRRRecord], completion: @escaping (Result<Int, Error>) -> Void) {
        queue.async {
            let result = Result { try self.commitLiveRR(records) }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func importLegacyLiveRR(_ samples: [LiveSample], completion: @escaping (Result<Int, Error>) -> Void) {
        queue.async {
            self.pendingLegacyLiveRR = samples
            let result = Result { try self.commitLiveRR([]) }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func flush(completion: @escaping (Result<Int, Error>) -> Void) {
        queue.async {
            let result = Result {
                _ = try self.commit([], token: nil)
                return try self.commitLiveRR([])
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    private func commitLiveRR(_ records: [LiveRRRecord]) throws -> Int {
        for record in records { pendingLiveRR[record.id] = record }
        do {
            let opened = try open()
            if let legacy = pendingLegacyLiveRR {
                liveRRCount = try opened.migrateLegacyLiveRR(legacy)
                pendingLegacyLiveRR = nil
            }
            let inserted = try opened.commitLiveRR(Array(pendingLiveRR.values))
            pendingLiveRR.removeAll(keepingCapacity: true)
            let count = try liveRRCount.map { $0 + inserted } ?? opened.liveRRCount()
            liveRRCount = count
            return count
        } catch {
            database = nil; liveRRCount = nil
            throw error
        }
    }

    private func open() throws -> HistoryDatabase {
        if let database { return database }
        let opened = try HistoryDatabase(url: databaseURL)
        try opened.migrateLegacyJSON(at: legacyURL)
        database = opened
        // A new connection has no data_version baseline for the cached window.
        invalidateWindow()
        return opened
    }

    private func commit(_ incoming: [V18Sample], token: String?) throws -> HistoryDatabase.CommitProgress {
        for sample in incoming {
            if let old = pending[sample.unix], !HistoricalRecordSelection.prefers(sample, over: old) { continue }
            pending[sample.unix] = sample
        }
        do {
            let progress = try open().commitReportingProgress(Array(pending.values), token: token)
            pending.removeAll(keepingCapacity: true)
            noteChanged(progress.changedSeconds)
            return progress
        } catch {
            // Reopen after a storage failure: don't reuse a connection whose
            // rollback may itself have failed. Pending rows survive the retry;
            // the existing database, WAL and legacy archive stay intact.
            database = nil
            throw error
        }
    }

    // MARK: - Incremental window

    private func invalidateWindow() {
        window.invalidate()
        windowDataVersion = nil
        changedSinceHydration.removeAll()
        changedOverflow = false
        incrementalSinceFull = 0
    }

    /// Remember which seconds a committed transaction inserted or upgraded.
    /// Bounded: past `changedSecondsLimit` the next hydration reads in full.
    private func noteChanged(_ seconds: [Int]) {
        guard window.isHydrated, !changedOverflow else { return }
        changedSinceHydration.formUnion(seconds)
        if changedSinceHydration.count > changedSecondsLimit {
            changedSinceHydration.removeAll()
            changedOverflow = true
        }
    }

    /// Same rows, same order as `HistoryDatabase.recentSamples()`, but after
    /// the first read only the changed seconds are decoded. Any doubt falls
    /// back to the full read.
    private func hydrateWindow() throws -> [V18Sample] {
        let opened = try open()
        if window.isHydrated, !changedOverflow,
           incrementalSinceFull < fullRefreshInterval,
           let knownVersion = windowDataVersion {
            let delta = try opened.windowDelta(changedSeconds: Array(changedSinceHydration),
                                               windowSeconds: window.windowSeconds)
            // A different data_version means another connection wrote rows
            // this writer never saw.
            if delta.dataVersion == knownVersion, let newest = delta.newest,
               window.apply(newest: newest, rows: delta.rows) {
                changedSinceHydration.removeAll(keepingCapacity: true)
                incrementalSinceFull += 1
                noteHydration(full: false)
                return window.samples
            }
        }
        let snapshot = try opened.windowSnapshot(windowSeconds: window.windowSeconds)
        window.reset(with: snapshot.samples)
        windowDataVersion = snapshot.dataVersion
        changedSinceHydration.removeAll(keepingCapacity: true)
        changedOverflow = false
        incrementalSinceFull = 0
        noteHydration(full: true)
        return snapshot.samples
    }
}

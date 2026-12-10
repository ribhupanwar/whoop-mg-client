import Foundation

/// Maps local capture filenames to their originating strap identifier without writing
/// identifying metadata into anonymized capture exports.
enum CaptureSourceRegistry {
    private static let defaultsKey = "strap.capture.sourceMap.v1"
    private static let orderKey = "strap.capture.sourceOrder.v1"
    private static let lock = NSLock()
    private static let maxEntries = 128

    static func register(filename: String, source: String, defaults: UserDefaults = .standard) {
        guard !filename.isEmpty, !source.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var map = (defaults.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
        var order = (defaults.stringArray(forKey: orderKey)) ?? []
        map[filename] = source
        order.removeAll { $0 == filename }
        order.append(filename)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            map.removeValue(forKey: evicted)
        }
        defaults.set(map, forKey: defaultsKey)
        defaults.set(order, forKey: orderKey)
    }

    static func source(for filename: String, defaults: UserDefaults = .standard) -> String? {
        guard !filename.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        let map = defaults.dictionary(forKey: defaultsKey) as? [String: String]
        guard let value = map?[filename], !value.isEmpty else { return nil }
        return value
    }
}

/// Rebuild the usable archive from raw JSONL already saved before trim ACKs.
/// No missing samples or beats are synthesized. Replays choose one whole record.
enum HistoricalCaptureRecovery {
    static func merged(_ samples: [V18Sample]) -> [Int: V18Sample] {
        var result: [Int: V18Sample] = [:]
        for sample in samples {
            if let old = result[sample.unix],
               !HistoricalRecordSelection.prefers(sample, over: old) { continue }
            result[sample.unix] = sample
        }
        return result
    }

    static func decodeLine(_ data: Data) -> V18Sample? {
        guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let frame = row["frame"] as? [String: Any],
              let hex = frame["inner"] as? String,
              let bytes = decodeHex(hex) else { return nil }
        return V18Decoder.decode(bytes)
    }

    private static func decodeHex(_ hex: String) -> [UInt8]? {
        // V20 optical buffers are 2,128 bytes (4,256 hex chars); 8,192 allows all known Gen5 records safely.
        guard hex.count <= 8192, hex.count.isMultiple(of: 2) else { return nil }
        let chars = Array(hex.utf8)
        guard chars.count.isMultiple(of: 2), chars.count <= 8192 else { return nil }
        func nibble(_ value: UInt8) -> UInt8? {
            switch value {
            case 48...57: return value - 48
            case 65...70: return value - 55
            case 97...102: return value - 87
            default: return nil
            }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        for index in stride(from: 0, to: chars.count, by: 2) {
            guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    private static func decodedFrames(in line: Data, reassemblers: inout [String: FrameReassembler]) -> [[UInt8]] {
        guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return [] }
        if let frame = row["frame"] as? [String: Any], let hex = frame["inner"] as? String,
           let bytes = decodeHex(hex) { return [bytes] }
        guard let hex = row["chunk"] as? String, let bytes = decodeHex(hex),
              let uuid = row["uuid"] as? String else { return [] }
        let reassembler = reassemblers[uuid] ?? FrameReassembler()
        reassemblers[uuid] = reassembler
        return reassembler.feed(bytes)
    }

    private static func samples(in line: Data, reassemblers: inout [String: FrameReassembler]) -> [V18Sample] {
        decodedFrames(in: line, reassemblers: &reassemblers).compactMap { V18Decoder.decode($0) }
    }

    /// The old replay returned only the latest 72 hours; enforce that same
    /// result during ingestion, not after accumulating a week of unique rows.
    /// A slack interval amortizes pruning. Out-of-order old records can never
    /// become eligible again because the frontier only moves forward.
    struct ReplayWindow {
        let windowSeconds: Int
        let pruneSlack: Int
        private(set) var records: [Int: V18Sample] = [:]
        private(set) var latest: Int?
        init(windowSeconds: Int = 72 * 3600, pruneSlack: Int = 4096) {
            self.windowSeconds = max(0, windowSeconds)
            self.pruneSlack = max(1, pruneSlack)
        }
        mutating func insert(_ sample: V18Sample) {
            let frontier = max(latest ?? sample.unix, sample.unix)
            latest = frontier
            guard sample.unix >= frontier - windowSeconds else { return }
            if let old = records[sample.unix], !HistoricalRecordSelection.prefers(sample, over: old) { return }
            records[sample.unix] = sample
            if records.count > windowSeconds + 1 + pruneSlack {
                let cutoff = frontier - windowSeconds
                records = records.filter { $0.key >= cutoff }
            }
        }
        var result: [V18Sample] {
            guard let latest else { return [] }
            return records.values.filter { $0.unix >= latest - windowSeconds }.sorted { $0.unix < $1.unix }
        }
    }

    struct ReplayAudit: Equatable {
        let completed: Bool
        let recoveredSamples: Int
        let recoveredRevisionFrames: Int
        let skippedUntaggedRevisionFiles: [String]
        let partialCaptureFiles: [String]
        let internalGapCount: Int
        let internalGapSeconds: Int
    }

    /// Production recovery streams bounded batches into SQLite. A stable
    /// file fingerprint is checkpointed only after all rows have committed.
    /// Cancellation leaves prior commits intact and the file eligible for retry.
    @discardableResult
    static func replayInto(directory: URL, database: HistoryDatabase,
                           now: Date = Date(), batchSize: Int = 1024,
                           sourceResolver: (String) -> String? = { CaptureSourceRegistry.source(for: $0) },
                           shouldContinue: () -> Bool = { true }) throws -> Bool {
        try replayIntoAudited(
            directory: directory,
            database: database,
            now: now,
            batchSize: batchSize,
            sourceResolver: sourceResolver,
            shouldContinue: shouldContinue
        ).completed
    }

    static func replayIntoAudited(directory: URL, database: HistoryDatabase,
                                  now: Date = Date(), batchSize: Int = 1024,
                                  sourceResolver: (String) -> String? = { CaptureSourceRegistry.source(for: $0) },
                                  shouldContinue: () -> Bool = { true }) throws -> ReplayAudit {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else {
            return ReplayAudit(
                completed: true, recoveredSamples: 0, recoveredRevisionFrames: 0,
                skippedUntaggedRevisionFiles: [], partialCaptureFiles: [],
                internalGapCount: 0, internalGapSeconds: 0
            )
        }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = try manager.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        let limit = min(4096, max(1, batchSize))
        func signature(_ values: URLResourceValues) -> String? {
            guard let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
            return "\(size):\(modified.timeIntervalSince1970)"
        }
        var totalSamplesRecovered = 0
        var totalRevisionsRecovered = 0
        var skippedUntaggedFiles: [String] = []
        var partialFiles: [String] = []
        var lastCommittedUnix: Int?
        var internalGapCount = 0
        var internalGapSeconds = 0
        var opticalSourcesToRebuild: Set<String> = []

        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "jsonl" {
            guard shouldContinue() else {
                return ReplayAudit(
                    completed: false,
                    recoveredSamples: totalSamplesRecovered,
                    recoveredRevisionFrames: totalRevisionsRecovered,
                    skippedUntaggedRevisionFiles: skippedUntaggedFiles,
                    partialCaptureFiles: partialFiles,
                    internalGapCount: internalGapCount,
                    internalGapSeconds: internalGapSeconds
                )
            }
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, let modified = values.contentModificationDate,
                  modified >= now.addingTimeInterval(-7 * 86400), let fingerprint = signature(values) else { continue }
            let key = "raw-replay-v1:" + file.lastPathComponent
            let revKey = "raw-rev-replay-v1:" + file.lastPathComponent
            let resolvedSource = sourceResolver(file.lastPathComponent)
            let needV18 = try database.metadata(key) != fingerprint
            let revMetadata = resolvedSource != nil ? try database.metadata(revKey) : nil
            let needRevisions = resolvedSource != nil && revMetadata != fingerprint
            var sawUntaggedNonV18Revision = false
            guard needV18 || needRevisions || resolvedSource == nil else { continue }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var pending = Data()
            var reassemblers: [String: FrameReassembler] = [:]
            var batch: [V18Sample] = []
            var revisionBatch: [[UInt8]] = []
            var sawOpticalRevisionFrames = false
            batch.reserveCapacity(limit)
            revisionBatch.reserveCapacity(256)
            // commitRevisionEvidenceBatched returns sqlite3_changes, so repeats
            // suppressed by INSERT OR IGNORE report 0 and its return value is not a
            // recovered count. Track acceptance per batch instead, and never mark a
            // file's revision replay complete when a batch failed: the marker is the
            // only thing that stops the frame from being imported on a later launch.
            var failedRevisionBatches = 0
            func commitRevisionBatch(_ frames: [[UInt8]], source: String) throws -> Int {
                guard !frames.isEmpty else { return 0 }
                do {
                    let changed = try database.commitRevisionEvidenceBatched(source: source, frames: frames)
                    totalRevisionsRecovered += frames.count
                    return changed
                } catch {
                    failedRevisionBatches += 1
                    throw error
                }
            }
            func accept(_ frames: [[UInt8]]) throws {
                for bytes in frames {
                    if needV18, let sample = V18Decoder.decode(bytes) {
                        if let prevUnix = lastCommittedUnix, sample.unix > prevUnix + 1 {
                            internalGapCount += 1
                            internalGapSeconds += sample.unix - prevUnix - 1
                        }
                        if lastCommittedUnix.map({ sample.unix > $0 }) ?? true {
                            lastCommittedUnix = sample.unix
                        }
                        batch.append(sample)
                        if batch.count >= limit {
                            _ = try database.commit(batch)
                            totalSamplesRecovered += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if HistoryDatabase.isPersistableRevisionFrame(bytes),
                       bytes.count > 1, bytes[1] != 18 {
                        if needRevisions, let src = resolvedSource {
                            if bytes[1] == 20 || bytes[1] == 26 {
                                sawOpticalRevisionFrames = true
                            }
                            revisionBatch.append(bytes)
                            if revisionBatch.count >= 256 {
                                let changed = try commitRevisionBatch(revisionBatch, source: src)
                                if changed > 0 && sawOpticalRevisionFrames {
                                    opticalSourcesToRebuild.insert(src)
                                }
                                revisionBatch.removeAll(keepingCapacity: true)
                            }
                        } else if resolvedSource == nil {
                            sawUntaggedNonV18Revision = true
                        }
                    }
                }
            }
            while shouldContinue() {
                let block = try autoreleasepool { () throws -> Data in
                    try handle.read(upToCount: 64 * 1024) ?? Data()
                }
                if block.isEmpty { break }
                try autoreleasepool {
                    pending.append(block)
                    var start = pending.startIndex
                    for index in pending.indices where pending[index] == 0x0A {
                        let line = Data(pending[start..<index])
                        start = pending.index(after: index)
                        try accept(decodedFrames(in: line, reassemblers: &reassemblers))
                    }
                    if start != pending.startIndex { pending.removeSubrange(pending.startIndex..<start) }
                    if pending.count > 1024 * 1024 { pending.removeAll(keepingCapacity: false) }
                }
            }
            // Never mark a cancelled or changing file complete. Committed rows
            // remain idempotent and raw data is never removed.
            guard shouldContinue() else {
                return ReplayAudit(
                    completed: false,
                    recoveredSamples: totalSamplesRecovered,
                    recoveredRevisionFrames: totalRevisionsRecovered,
                    skippedUntaggedRevisionFiles: skippedUntaggedFiles,
                    partialCaptureFiles: partialFiles,
                    internalGapCount: internalGapCount,
                    internalGapSeconds: internalGapSeconds
                )
            }
            var hadTruncatedTrailingLine = false
            try autoreleasepool {
                let trailingFrames = decodedFrames(in: pending, reassemblers: &reassemblers)
                let trimmedPending = pending.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }
                if !trimmedPending.isEmpty && trailingFrames.isEmpty {
                    hadTruncatedTrailingLine = true
                }
                try accept(trailingFrames)
                if needV18, !batch.isEmpty {
                    _ = try database.commit(batch)
                    totalSamplesRecovered += batch.count
                }
                if needRevisions, let src = resolvedSource, !revisionBatch.isEmpty {
                    let changed = try commitRevisionBatch(revisionBatch, source: src)
                    if changed > 0 && sawOpticalRevisionFrames {
                        opticalSourcesToRebuild.insert(src)
                    }
                    revisionBatch.removeAll(keepingCapacity: true)
                }
            }
            if hadTruncatedTrailingLine {
                partialFiles.append(file.lastPathComponent)
            }
            if sawUntaggedNonV18Revision {
                skippedUntaggedFiles.append(file.lastPathComponent)
            }
            // Re-read attributes without the directory enumeration's cached values.
            var fresh = file
            fresh.removeAllCachedResourceValues()
            let after = try fresh.resourceValues(forKeys: keys)
            if signature(after) == fingerprint {
                if needV18 { try database.markRawReplayComplete(key: key, fingerprint: fingerprint) }
                if needRevisions, failedRevisionBatches == 0 {
                    try database.markRawReplayComplete(key: revKey, fingerprint: fingerprint)
                }
            } else {
                partialFiles.append(file.lastPathComponent)
            }
        }
        for src in opticalSourcesToRebuild.sorted() {
            guard shouldContinue() else {
                return ReplayAudit(
                    completed: false,
                    recoveredSamples: totalSamplesRecovered,
                    recoveredRevisionFrames: totalRevisionsRecovered,
                    skippedUntaggedRevisionFiles: skippedUntaggedFiles,
                    partialCaptureFiles: partialFiles,
                    internalGapCount: internalGapCount,
                    internalGapSeconds: internalGapSeconds
                )
            }
            _ = try database.ensureOpticalRespiratoryBurstsCurrent(source: src)
        }
        return ReplayAudit(
            completed: true,
            recoveredSamples: totalSamplesRecovered,
            recoveredRevisionFrames: totalRevisionsRecovered,
            skippedUntaggedRevisionFiles: skippedUntaggedFiles,
            partialCaptureFiles: partialFiles,
            internalGapCount: internalGapCount,
            internalGapSeconds: internalGapSeconds
        )
    }

    static func read(directory: URL, now: Date = Date()) -> [V18Sample] {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        )) ?? []
        var window = ReplayWindow()
        // Retention is 72 hours; inspect a week of captures to include long
        // interrupted syncs, while keeping startup work bounded to recent files.
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "jsonl" {
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified >= now.addingTimeInterval(-7 * 86400),
                  let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            var pending = Data()
            var reassemblers: [String: FrameReassembler] = [:]
            while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                pending.append(chunk)
                // Scan each buffer once and compact only once, rather than
                // shifting the unread suffix for every JSONL record.
                var start = pending.startIndex
                for index in pending.indices where pending[index] == 0x0A {
                    let line = Data(pending[start..<index])
                    start = pending.index(after: index)
                    for sample in samples(in: line, reassemblers: &reassemblers) {
                        window.insert(sample)
                    }
                }
                if start != pending.startIndex { pending.removeSubrange(pending.startIndex..<start) }
                // A truncated/malformed giant row must not grow memory forever.
                if pending.count > 1024 * 1024 { pending.removeAll() }
            }
            // A crash can truncate the final line; only complete frame rows survive.
            for sample in samples(in: pending, reassemblers: &reassemblers) {
                window.insert(sample)
            }
        }
        return window.result
    }
}

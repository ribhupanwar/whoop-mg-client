import Foundation

/// Maps local capture filenames to their originating strap identifier without writing
/// identifying metadata into anonymized capture exports.
enum CaptureSourceRegistry {
    private static let defaultsKey = "strap.capture.sourceMap.v1"
    private static let orderKey = "strap.capture.sourceOrder.v1"
    private static let lock = NSLock()
    private static let maxEntries = 8192

    static func register(
        filename: String,
        source: String,
        confidence: String = "explicit_runtime",
        defaults: UserDefaults = .standard,
        database: HistoryDatabase? = nil
    ) {
        guard !filename.isEmpty, !source.isEmpty else { return }
        lock.lock()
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
        lock.unlock()
        try? database?.registerCaptureSource(filename: filename, source: source, confidence: confidence)
    }

    static func snapshot(defaults: UserDefaults = .standard) -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    static func source(
        for filename: String,
        defaults: UserDefaults = .standard,
        database: HistoryDatabase? = nil
    ) -> String? {
        guard !filename.isEmpty else { return nil }
        lock.lock()
        let map = defaults.dictionary(forKey: defaultsKey) as? [String: String]
        let value = map?[filename]
        lock.unlock()
        if let value, !value.isEmpty {
            return value
        }
        return try? database?.attributedSource(forCapture: filename)
    }
}

/// Rebuild the usable archive from captures saved before trim ACKs.
/// No missing samples or beats are synthesized. Replays choose one whole record.
enum HistoricalCaptureRecovery {
    /// Explicit owner action only. Select existing closed historical capture files
    /// before the confirmation cutoff, never future captures or other raw exports.
    /// This grants ownership provenance, not decoder validity or a BLE trim ACK.
    static func registerOwnerConfirmedLegacyCaptures(
        directory: URL, database: HistoryDatabase, source: String, cutoff: Date,
        registry: [String: String] = CaptureSourceRegistry.snapshot()
    ) throws -> Int {
        try database.validateOwnerLegacyBackfillSource(source)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey,
                                        .contentModificationDateKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        let inventory = Dictionary(uniqueKeysWithValues: try database.allCaptureInventoryEntries()
            .map { ($0.filename, $0) })
        var candidates: [(filename: String, size: Int64, modified: Double)] = []
        for file in files {
            let filename = file.lastPathComponent
            // CaptureWriter's historical capture naming scheme. Other research
            // exports or user-imported arbitrary names require separate review.
            guard file.pathExtension == "jsonl", filename.hasPrefix("capture-"),
                  let _ = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.suffix(36))),
                  filename.count == 66 else { continue }
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, modified <= cutoff,
                  let size = values.fileSize, size > 0 else { continue }
            let known = [registry[filename], inventory[filename]?.source].compactMap { $0 }
            guard known.allSatisfy({ $0 == source }) else {
                throw HistoryDatabase.Failure(message: "Existing capture identity contradicts the paired band.")
            }
            if known.isEmpty {
                candidates.append((filename, Int64(size), modified.timeIntervalSince1970))
            }
        }
        return try database.registerOwnerConfirmedLegacySources(
            captures: candidates.sorted { $0.filename < $1.filename }, source: source)
    }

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

    private static let sequenceReplayByteLimit = 16 * 1024 * 1024
    // END-only retries can create many short captures ahead of the original
    // complete bursts. Retain the byte budget while looking past those files.
    private static let sequenceReplayCaptureLimit = 256

    private static func readSequenceCapture(
        directory: URL, filename: String, maxBytes: Int, registeredSize: Int64? = nil
    ) throws -> Data? {
        guard filename.hasSuffix("." + CaptureRecord.fileExtension),
              filename == URL(fileURLWithPath: filename).lastPathComponent else { return nil }
        let file = directory.appendingPathComponent(filename)
        guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= maxBytes,
              registeredSize == nil || registeredSize == 0 || registeredSize == Int64(size),
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: size), bytes.count == size else { return nil }
        return bytes
    }

    /// Search already attributed captures for gap candidates without importing
    /// rows or trusting decoded mirrors. SQLite separately compares every field.
    static func sequenceCandidates(
        directory: URL, inventory: [HistoryDatabase.CaptureInventoryEntry],
        receipt: HistoryBurstReceipt
    ) throws -> Set<Data> {
        var remaining = sequenceReplayByteLimit
        var candidates = Set<Data>()
        for entry in inventory.lazy.filter({
            $0.source == receipt.device && $0.sourceConfidence == "explicit_runtime" &&
            $0.filename != receipt.capture && $0.filename.hasSuffix("." + CaptureRecord.fileExtension)
        }).prefix(sequenceReplayCaptureLimit) {
            guard remaining > 0 else { break }
            guard let bytes = try readSequenceCapture(directory: directory, filename: entry.filename,
                                                      maxBytes: remaining, registeredSize: entry.fileSize)
            else { continue }
            remaining -= bytes.count
            candidates.formUnion(sequenceCandidates(in: bytes, gaps: receipt.gaps))
        }
        return candidates
    }

    static func containsBurstReceipt(directory: URL, receipt: HistoryBurstReceipt) throws -> Bool {
        guard let bytes = try readSequenceCapture(directory: directory, filename: receipt.capture,
                                                   maxBytes: sequenceReplayByteLimit) else { return false }
        return containsBurstReceipt(in: bytes, receipt: receipt)
    }

    static func containsBurstReceipt(in bytes: Data, receipt: HistoryBurstReceipt) -> Bool {
        var found = false
        scanVerifiedBursts(in: bytes) { end, transport in
            found = end == receipt.end && transport.frameDigests == receipt.frameDigests
            return !found
        }
        return found
    }

    static func sequenceCandidates(in bytes: Data, gaps: [UInt32: HistorySequenceWindow]) -> Set<Data> {
        var candidates = Set<Data>()
        scanVerifiedBursts(in: bytes) { _, transport in
            for payload in transport.v18Frames {
                guard let header = V18Decoder.header(of: Array(payload)),
                      gaps[header.recordIndex]?.matchesArchive(unix: Int(header.unix), subsecQ15: header.subsecQ15) == true else { continue }
                candidates.insert(payload)
            }
            return true
        }
        return candidates
    }

    private static func scanVerifiedBursts(
        in bytes: Data, visit: (Data, HistoryBurstFrameAccounting.Evidence) -> Bool
    ) {
        guard bytes.starts(with: CaptureRecord.fileHeader) else { return }
        var offset = CaptureRecord.fileHeader.count
        let reassembler = FrameReassembler()
        var accounting = HistoryBurstFrameAccounting()
        var clean = false
        while offset < bytes.endIndex {
            guard case .entry(let record) = CaptureRecord.read(bytes, at: &offset) else { return }
            // Data notifications contain the original wire bytes. Mirrors,
            // control traffic and capture markers cannot establish membership.
            guard record.kind == .chunk, record.channel.lowercased() == "fd4b0005-cce1-4033-93ce-002d5875f58a"
            else { continue }
            let previousDropped = reassembler.droppedBytes
            let frames = reassembler.feed(record.payload,
                now: Date(timeIntervalSinceReferenceDate: Double(record.elapsedTicks) / 10_000))
            let chunkClean = previousDropped == reassembler.droppedBytes
            if !chunkClean { clean = false }
            for frame in frames {
                if frame.count >= 3, frame[0] == BandPacket.metadata {
                    switch frame[2] {
                    case BandPacket.historyStart:
                        accounting.begin()
                        clean = chunkClean
                    case BandPacket.historyEnd:
                        let transport = accounting.seal()
                        let end = Data(frame)
                        if clean, transport.hasScopedBurst, transport.unclassifiedFrames == 0,
                           let count = HistoryBurstReceipt.frameCount(in: end),
                           count > 0, transport.total == count, transport.distinctFrames == count,
                           !visit(end, transport) { return }
                        clean = false
                    default: break
                    }
                } else if accounting.observe(frame, onDataCharacteristic: true),
                          frame.first == BandPacket.historicalData,
                          !HistoryDatabase.isPersistableRevisionFrame(frame) {
                    clean = false
                }
            }
        }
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

    private static func decodedFrames(in line: Data, reassemblers: inout [String: FrameReassembler],
                                      requireWireCRCForRevisions: Bool = false) -> [[UInt8]] {
        guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return [] }
        if let frame = row["frame"] as? [String: Any], let hex = frame["inner"] as? String,
           let bytes = decodeHex(hex) {
            // Owner-confirmed legacy revision replay accepts only independently
            // reassembled wire frames, not asserted decoded mirrors.
            if requireWireCRCForRevisions, bytes.count > 1,
               (bytes[0] == 0x2F || bytes[0] == 0x2B), bytes[1] != 18 {
                return []
            }
            return [bytes]
        }
        guard let hex = row["chunk"] as? String, let bytes = decodeHex(hex),
              let uuid = row["uuid"] as? String else { return [] }
        let reassembler = reassemblers[uuid] ?? FrameReassembler()
        reassemblers[uuid] = reassembler
        return reassembler.feed(bytes)
    }

    private static func nextFrames(in data: Data, offset: inout Int, compact: Bool,
                                   reassemblers: inout [String: FrameReassembler],
                                   damaged: inout Bool, atEOF: Bool = false,
                                   requireWireCRCForRevisions: Bool = false) -> [[UInt8]]? {
        if compact {
            switch CaptureRecord.read(data, at: &offset) {
            case .incomplete:
                guard atEOF else { return nil }
                // An incomplete final record can also be a corrupted length
                // ahead of later intact records. Scan the bounded suffix.
                damaged = true
                offset += 1
                reassemblers.removeAll()
                return []
            case .invalid:
                damaged = true
                reassemblers.removeAll()
                return []
            case .entry(let record):
                switch record.kind {
                case .frame: return [[UInt8](record.payload)]
                case .marker: return []
                case .chunk:
                    if record.channel == "2a37" || record.channel.hasPrefix("00002a37")
                        || record.channel.hasPrefix("fd4b0007") { return [] }
                    let worker = reassemblers[record.channel] ?? FrameReassembler()
                    reassemblers[record.channel] = worker
                    let time = Date(timeIntervalSinceReferenceDate: Double(record.elapsedTicks) / 10_000)
                    return worker.feed(record.payload, now: time)
                }
            }
        }
        guard let end = data[offset..<data.endIndex].firstIndex(of: 0x0A) else { return nil }
        let line = data[offset..<end]
        offset = end + 1
        return decodedFrames(in: line, reassemblers: &reassemblers,
                             requireWireCRCForRevisions: requireWireCRCForRevisions)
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

    enum ReplayScope: Equatable {
        case all
        case recentOnly(maxAgeSeconds: TimeInterval = 72 * 3600)
        case olderBacklog(minAgeSeconds: TimeInterval = 72 * 3600)

        func includes(modified: Date, now: Date) -> Bool {
            switch self {
            case .all:
                return true
            case .recentOnly(let maxAge):
                return modified >= now.addingTimeInterval(-maxAge)
            case .olderBacklog(let minAge):
                return modified < now.addingTimeInterval(-minAge)
            }
        }
    }

    struct ReplayBudget: Equatable {
        let maxFilesPerPass: Int
        let maxBytesPerPass: Int64
        let maxWallTimeSeconds: TimeInterval

        static let unbounded = ReplayBudget(
            maxFilesPerPass: .max,
            maxBytesPerPass: .max,
            maxWallTimeSeconds: .infinity
        )

        static let backgroundDefault = ReplayBudget(
            maxFilesPerPass: 16,
            maxBytesPerPass: 4 * 1024 * 1024,
            maxWallTimeSeconds: 0.75
        )

        static let backgroundBacklogSlice = ReplayBudget(
            maxFilesPerPass: 8,
            maxBytesPerPass: 2 * 1024 * 1024,
            maxWallTimeSeconds: 0.35
        )
    }

    struct ReplayAudit: Equatable {
        let completed: Bool
        let recoveredSamples: Int
        let recoveredRevisionFrames: Int
        let skippedUntaggedRevisionFiles: [String]
        let partialCaptureFiles: [String]
        let internalGapCount: Int
        let internalGapSeconds: Int
        var attemptedRevisionRecords: Int = 0
        var structurallyValidRevisionRecords: Int = 0
        var newlyInsertedRevisionRecords: Int = 0
        var exactDuplicateRevisionRecords: Int = 0
        var crossTransportDuplicateRevisionRecords: Int = 0
        var conflictingRevisionPayloads: Int = 0
        var rejectedRevisionRecords: Int = 0
        var rejectedRevisionReasons: [String: Int] = [:]
        var failedTransactions: Int = 0
        var durablyPersistedRevisionRecords: Int = 0
        var unattributedRevisionRecords: Int = 0
        var filesProcessed: Int = 0
        var bytesProcessed: Int64 = 0
        var remainingPendingFiles: Int = 0
        var opticalDirtySources: Set<String> = []
        var errors: [String] = []
    }

    /// Production recovery streams bounded batches into SQLite. File inventory,
    /// verified source attribution, completion markers, and byte-offset checkpoints
    /// commit atomically with decoded rows so interruption or failure never skips
    /// or loses data.
    @discardableResult
    static func replayInto(directory: URL, database: HistoryDatabase,
                           now: Date = Date(), batchSize: Int = 1024,
                           budget: ReplayBudget = .unbounded,
                           scope: ReplayScope = .all,
                           sourceResolver: (String) -> String? = { CaptureSourceRegistry.source(for: $0) },
                           shouldContinue: () -> Bool = { true }) throws -> Bool {
        try replayIntoAudited(
            directory: directory,
            database: database,
            now: now,
            batchSize: batchSize,
            budget: budget,
            scope: scope,
            sourceResolver: sourceResolver,
            shouldContinue: shouldContinue
        ).completed
    }

    static func replayIntoAudited(directory: URL, database: HistoryDatabase,
                                  now: Date = Date(), batchSize: Int = 1024,
                                  budget: ReplayBudget = .unbounded,
                                  scope: ReplayScope = .all,
                                  rebuildOpticalBeforeReturn: Bool = true,
                                  adaptiveBatching: Bool = false,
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
        var sizer = AdaptiveBatchSizer(initial: min(4096, max(1, batchSize)), maximum: 4096,
                                       enabled: adaptiveBatching)
        var limit = sizer.size
        let passStart = Date()

        func signature(size: Int, modified: Date) -> String {
            "\(size):\(modified.timeIntervalSince1970)"
        }

        let inventoryByFile = Dictionary(
            uniqueKeysWithValues: try database.allCaptureInventoryEntries().map { ($0.filename, $0) }
        )

        var totalSamplesRecovered = 0
        var totalRevisionsRecovered = 0
        var skippedUntaggedFiles: [String] = []
        var partialFiles: [String] = []
        var lastCommittedUnix: Int?
        var internalGapCount = 0
        var internalGapSeconds = 0
        var opticalSourcesToRebuild: Set<String> = []
        var totalAttempted = 0
        var totalValid = 0
        var totalNewlyInserted = 0
        var totalExactDup = 0
        var totalCrossDup = 0
        var totalConflicts = 0
        var totalRejected = 0
        var totalRejectedReasons: [String: Int] = [:]
        var totalFailedTx = 0
        var totalDurablyPersisted = 0
        var totalUnattributed = 0
        var filesProcessed = 0
        var bytesProcessed: Int64 = 0
        var errors: [String] = []

        func makeAudit(completed: Bool, remaining: Int) -> ReplayAudit {
            ReplayAudit(
                completed: completed,
                recoveredSamples: totalSamplesRecovered,
                recoveredRevisionFrames: totalRevisionsRecovered,
                skippedUntaggedRevisionFiles: skippedUntaggedFiles,
                partialCaptureFiles: partialFiles,
                internalGapCount: internalGapCount,
                internalGapSeconds: internalGapSeconds,
                attemptedRevisionRecords: totalAttempted,
                structurallyValidRevisionRecords: totalValid,
                newlyInsertedRevisionRecords: totalNewlyInserted,
                exactDuplicateRevisionRecords: totalExactDup,
                crossTransportDuplicateRevisionRecords: totalCrossDup,
                conflictingRevisionPayloads: totalConflicts,
                rejectedRevisionRecords: totalRejected,
                rejectedRevisionReasons: totalRejectedReasons,
                failedTransactions: totalFailedTx,
                durablyPersistedRevisionRecords: totalDurablyPersisted,
                unattributedRevisionRecords: totalUnattributed,
                filesProcessed: filesProcessed,
                bytesProcessed: bytesProcessed,
                remainingPendingFiles: max(0, remaining),
                opticalDirtySources: opticalSourcesToRebuild,
                errors: errors
            )
        }

        struct CandidateFile {
            let url: URL
            let filename: String
            let fileSize: Int64
            let modified: Date
            let fingerprint: String
            let resolvedSource: String?
            let existingEntry: HistoryDatabase.CaptureInventoryEntry?
            let needV18: Bool
            let needRevisions: Bool
            let resumeOffset: Int64
            let isRecent: Bool
        }

        let recentCutoff = now.addingTimeInterval(-3 * 86400)
        var candidates: [CandidateFile] = []

        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where CaptureRecord.supports(file) {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  let size = values.fileSize else { continue }
            guard scope.includes(modified: modified, now: now) else { continue }
            let filename = file.lastPathComponent
            let fingerprint = signature(size: size, modified: modified)
            let existingEntry = inventoryByFile[filename]
            let registrySource = sourceResolver(filename)
            if let durable = existingEntry?.source, let registrySource, durable != registrySource {
                // An inconsistent cache must never override durable attribution.
                errors.append(filename + ": conflicting capture source; replay skipped")
                continue
            }
            let resolvedSource = existingEntry?.source ?? registrySource
            if let entry = existingEntry, entry.sourceConfidence == "owner_confirmed_same_band",
               (entry.fileSize != Int64(size) || abs(entry.modifiedUnix - modified.timeIntervalSince1970) > 0.001) {
                // Consent was for a closed file, not later appends/replacements.
                errors.append(filename + ": confirmed legacy capture changed; replay skipped")
                continue
            }

            let entryMatchesUnchangedFile = existingEntry.map {
                $0.fileSize == Int64(size) && abs($0.modifiedUnix - modified.timeIntervalSince1970) <= 0.001
            } ?? false

            // Fast O(1) skip using capture_inventory without querying history_meta per file.
            if entryMatchesUnchangedFile, let entry = existingEntry {
                if let src = resolvedSource {
                    if entry.v18Complete && entry.revisionComplete && entry.source == src {
                        continue
                    }
                } else {
                    if entry.v18Complete && (entry.status == "isolated_unattributed" || entry.unattributedRecords > 0) {
                        skippedUntaggedFiles.append(filename)
                        totalUnattributed += entry.unattributedRecords
                        continue
                    }
                    if entry.v18Complete && (entry.status == "completed_v18_only" || entry.revisionComplete) {
                        continue
                    }
                }
            }

            let key = "raw-replay-v1:" + filename
            let revKey = "raw-rev-replay-v1:" + filename

            let needV18: Bool
            if entryMatchesUnchangedFile, let entry = existingEntry, entry.v18Complete {
                needV18 = false
            } else {
                needV18 = try database.metadata(key) != fingerprint
            }

            let needRevisions: Bool
            if let src = resolvedSource {
                if entryMatchesUnchangedFile, let entry = existingEntry, entry.revisionComplete, entry.source == src {
                    needRevisions = false
                } else {
                    needRevisions = try database.metadata(revKey) != fingerprint
                }
            } else {
                needRevisions = false
            }

            if !needV18 && !needRevisions && resolvedSource != nil {
                continue
            }

            let resumeOffset: Int64
            if let entry = existingEntry,
               entry.byteOffset > 0,
               entry.byteOffset <= Int64(size),
               abs(entry.modifiedUnix - modified.timeIntervalSince1970) <= 0.001 || Int64(size) > entry.fileSize {
                // If verified source attribution became available for a previously isolated
                // capture (including after db.registerCaptureSource populated entry.source),
                // re-scan from byte 0 so all unattributed revision frames are recovered.
                let needsRescanForLateAttribution = needRevisions && (
                    entry.status == "isolated_unattributed"
                    || entry.unattributedRecords > 0
                    || (!entry.revisionComplete && entry.byteOffset >= Int64(size))
                )
                if needsRescanForLateAttribution {
                    resumeOffset = 0
                } else {
                    resumeOffset = entry.byteOffset
                }
            } else {
                resumeOffset = 0
            }

            candidates.append(CandidateFile(
                url: file,
                filename: filename,
                fileSize: Int64(size),
                modified: modified,
                fingerprint: fingerprint,
                resolvedSource: resolvedSource,
                existingEntry: existingEntry,
                needV18: needV18,
                needRevisions: needRevisions,
                resumeOffset: resumeOffset,
                isRecent: modified >= recentCutoff
            ))
        }

        // Fair scheduling: keep recent (72h) captures first in chronological filename order,
        // then resume older historical backlog newest-first so morning sync is never starved.
        let orderedCandidates = candidates.sorted { lhs, rhs in
            if lhs.isRecent != rhs.isRecent { return lhs.isRecent }
            if lhs.isRecent { return lhs.filename < rhs.filename }
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            return lhs.filename < rhs.filename
        }

        for (candidateIdx, candidate) in orderedCandidates.enumerated() {
            let remainingFiles = orderedCandidates.count - candidateIdx
            if !shouldContinue() {
                return makeAudit(completed: false, remaining: remainingFiles)
            }
            if filesProcessed > 0 && (
                filesProcessed >= budget.maxFilesPerPass
                || bytesProcessed >= budget.maxBytesPerPass
                || Date().timeIntervalSince(passStart) >= budget.maxWallTimeSeconds
            ) {
                return makeAudit(completed: false, remaining: remainingFiles)
            }

            let file = candidate.url
            let filename = candidate.filename
            let key = "raw-replay-v1:" + filename
            let revKey = "raw-rev-replay-v1:" + filename
            let resolvedSource = candidate.resolvedSource
            let needV18 = candidate.needV18
            let needRevisions = candidate.needRevisions
            let effectiveNeedRevisions = needRevisions || (resolvedSource != nil && candidate.existingEntry?.revisionComplete == false)

            let ownerConfirmed = candidate.existingEntry?.sourceConfidence == "owner_confirmed_same_band"
            let compact = file.pathExtension == CaptureRecord.fileExtension
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var readOffset = candidate.resumeOffset
            if compact {
                let header = try handle.read(upToCount: CaptureRecord.fileHeader.count)
                guard header == CaptureRecord.fileHeader else {
                    partialFiles.append(filename)
                    filesProcessed += 1
                    continue
                }
                readOffset = max(readOffset, Int64(CaptureRecord.fileHeader.count))
            }
            if readOffset > 0 {
                try handle.seek(toOffset: UInt64(readOffset))
            }

            var currentEntry = candidate.existingEntry ?? HistoryDatabase.CaptureInventoryEntry(
                filename: filename,
                source: resolvedSource,
                sourceConfidence: resolvedSource != nil ? "verified_registry" : "unattributed",
                fileSize: candidate.fileSize,
                modifiedUnix: candidate.modified.timeIntervalSince1970,
                byteOffset: candidate.resumeOffset,
                v18Complete: false,
                revisionComplete: false,
                status: "in_progress",
                attemptedRecords: 0,
                validRecords: 0,
                newlyInsertedRecords: 0,
                exactDuplicates: 0,
                crossTransportDuplicates: 0,
                conflictingPayloads: 0,
                rejectedRecords: 0,
                failedTransactions: 0,
                unattributedRecords: 0,
                durablyPersistedRecords: 0,
                lastError: nil,
                updatedUnix: now.timeIntervalSince1970
            )
            currentEntry.fileSize = candidate.fileSize
            currentEntry.modifiedUnix = candidate.modified.timeIntervalSince1970
            if candidate.resumeOffset == 0 {
                currentEntry.byteOffset = 0
                currentEntry.unattributedRecords = 0
                currentEntry.rejectedRecords = 0
            }
            if let src = resolvedSource, currentEntry.source == nil {
                currentEntry.source = src
                currentEntry.sourceConfidence = "verified_registry"
            }

            var pending = Data()
            var reassemblers: [String: FrameReassembler] = [:]
            var batch: [V18Sample] = []
            var revisionBatch: [[UInt8]] = []
            var sawUntaggedNonV18Revision = false
            var pendingRejectedSafe = 0
            var pendingUnattributedSafe = 0
            var pendingRejectedInFlight = 0
            var pendingUnattributedInFlight = 0
            var bytesReadInFile = candidate.resumeOffset
            var lastSafeOffset = readOffset
            var fileFailedTx = 0

            batch.reserveCapacity(limit)
            revisionBatch.reserveCapacity(256)

            func accept(_ frames: [[UInt8]]) {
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
                    }
                    let isRevisionTransport = bytes.first == 0x2F || bytes.first == 0x2B
                    let isNonV18Revision = bytes.count > 1 && bytes[1] != 18
                    if isRevisionTransport && isNonV18Revision {
                        switch HistoryDatabase.validateRevisionFrame(bytes) {
                        case .valid:
                            if effectiveNeedRevisions, resolvedSource != nil {
                                revisionBatch.append(bytes)
                            } else if resolvedSource == nil {
                                sawUntaggedNonV18Revision = true
                                pendingUnattributedInFlight += 1
                            }
                        case .rejected(let reason):
                            totalRejectedReasons[reason, default: 0] += 1
                            pendingRejectedInFlight += 1
                        }
                    }
                }
            }

            func promoteSafeCounters() {
                if pendingRejectedInFlight > 0 {
                    pendingRejectedSafe += pendingRejectedInFlight
                    totalAttempted += pendingRejectedInFlight
                    totalRejected += pendingRejectedInFlight
                    pendingRejectedInFlight = 0
                }
                if pendingUnattributedInFlight > 0 {
                    pendingUnattributedSafe += pendingUnattributedInFlight
                    totalAttempted += pendingUnattributedInFlight
                    totalValid += pendingUnattributedInFlight
                    totalUnattributed += pendingUnattributedInFlight
                    pendingUnattributedInFlight = 0
                }
            }

            func flushAtomicBatch(
                safeOffset: Int64,
                finalStatus: String?,
                v18Done: Bool?,
                revDone: Bool?,
                completionMetaKeys: [(key: String, fingerprint: String)] = []
            ) -> Bool {
                var checkpoint = currentEntry
                checkpoint.byteOffset = safeOffset
                checkpoint.rejectedRecords += pendingRejectedSafe
                checkpoint.unattributedRecords += pendingUnattributedSafe
                if let v18Done { checkpoint.v18Complete = v18Done }
                if let revDone { checkpoint.revisionComplete = revDone }
                if let finalStatus { checkpoint.status = finalStatus }

                do {
                    let began = ProcessInfo.processInfo.systemUptime
                    let flushed = batch.count
                    let result = try database.commitReplayBatchAtomically(
                        v18Samples: batch,
                        revisionSource: resolvedSource,
                        revisionFrames: revisionBatch,
                        inventoryCheckpoint: checkpoint,
                        completionMetaKeys: completionMetaKeys
                    )
                    sizer.record(count: flushed, seconds: ProcessInfo.processInfo.systemUptime - began)
                    limit = sizer.size
                    totalSamplesRecovered += batch.count
                    totalRevisionsRecovered += result.revisionOutcome.structurallyValidRecords
                    totalAttempted += result.revisionOutcome.attemptedRecords
                    totalValid += result.revisionOutcome.structurallyValidRecords
                    totalNewlyInserted += result.revisionOutcome.newlyInsertedRecords
                    totalExactDup += result.revisionOutcome.exactDuplicates
                    totalCrossDup += result.revisionOutcome.crossTransportDuplicates
                    totalConflicts += result.revisionOutcome.conflictingPayloads
                    totalDurablyPersisted += result.revisionOutcome.durablyPersistedRecords
                    if result.revisionOutcome.opticalDirtyTouched, let src = resolvedSource {
                        opticalSourcesToRebuild.insert(src)
                    }
                    currentEntry = checkpoint
                    currentEntry.attemptedRecords += result.revisionOutcome.attemptedRecords
                    currentEntry.validRecords += result.revisionOutcome.structurallyValidRecords
                    currentEntry.newlyInsertedRecords += result.revisionOutcome.newlyInsertedRecords
                    currentEntry.exactDuplicates += result.revisionOutcome.exactDuplicates
                    currentEntry.crossTransportDuplicates += result.revisionOutcome.crossTransportDuplicates
                    currentEntry.conflictingPayloads += result.revisionOutcome.conflictingPayloads
                    currentEntry.durablyPersistedRecords += result.revisionOutcome.durablyPersistedRecords
                    pendingRejectedSafe = 0
                    pendingUnattributedSafe = 0
                    batch.removeAll(keepingCapacity: true)
                    revisionBatch.removeAll(keepingCapacity: true)
                    return true
                } catch {
                    fileFailedTx += 1
                    totalFailedTx += 1
                    errors.append("\(filename): \(error.localizedDescription)")
                    return false
                }
            }

            var lineOffsetBase = readOffset
            var damagedRecord = false
            var eofReached = false
            var budgetOrCancelStop = false

            while shouldContinue() {
                let block = try autoreleasepool { () throws -> Data in
                    try handle.read(upToCount: 64 * 1024) ?? Data()
                }
                if block.isEmpty {
                    eofReached = true
                    if !compact || pending.isEmpty { break }
                }
                bytesReadInFile += Int64(block.count)
                bytesProcessed += Int64(block.count)
                var abortedInBlock = false
                autoreleasepool {
                    pending.append(block)
                    var start = pending.startIndex
                    var previous = start
                    while start < pending.endIndex, let frames = nextFrames(
                        in: pending, offset: &start, compact: compact,
                        reassemblers: &reassemblers, damaged: &damagedRecord, atEOF: eofReached,
                        requireWireCRCForRevisions: ownerConfirmed
                    ) {
                        lineOffsetBase += Int64(start - previous)
                        previous = start
                        accept(frames)

                        let reassemblersClean = reassemblers.values.allSatisfy { $0.pending == 0 }
                        let safeToResume = reassemblersClean && !damagedRecord
                        if safeToResume {
                            lastSafeOffset = lineOffsetBase
                            promoteSafeCounters()
                        }

                        if batch.count >= limit || revisionBatch.count >= 256 {
                            let checkpointOffset = safeToResume ? lineOffsetBase : lastSafeOffset
                            if !flushAtomicBatch(safeOffset: checkpointOffset, finalStatus: "in_progress", v18Done: nil, revDone: nil) {
                                abortedInBlock = true
                                break
                            }
                        }

                        if !shouldContinue()
                            || (bytesProcessed >= budget.maxBytesPerPass && reassemblersClean)
                            || (Date().timeIntervalSince(passStart) >= budget.maxWallTimeSeconds && reassemblersClean) {
                            let checkpointOffset = safeToResume ? lineOffsetBase : lastSafeOffset
                            _ = flushAtomicBatch(safeOffset: checkpointOffset, finalStatus: "in_progress", v18Done: nil, revDone: nil)
                            budgetOrCancelStop = true
                            abortedInBlock = true
                            break
                        }
                    }
                    if start != pending.startIndex { pending.removeSubrange(pending.startIndex..<start) }
                    if !compact && pending.count > 1024 * 1024 {
                        // Keep byte offset synchronized even when discarding an oversized malformed line.
                        lineOffsetBase += Int64(pending.count)
                        pending.removeAll(keepingCapacity: false)
                    }
                }
                if abortedInBlock || eofReached { break }
            }

            if fileFailedTx > 0 {
                return makeAudit(completed: false, remaining: remainingFiles)
            }
            if !shouldContinue() || budgetOrCancelStop || !eofReached {
                if !batch.isEmpty || !revisionBatch.isEmpty || pendingRejectedSafe > 0 || pendingUnattributedSafe > 0 {
                    let reassemblersClean = reassemblers.values.allSatisfy { $0.pending == 0 }
                    if reassemblersClean && !damagedRecord {
                        lastSafeOffset = lineOffsetBase
                        promoteSafeCounters()
                    }
                    let checkpointOffset = reassemblersClean && !damagedRecord ? lineOffsetBase : lastSafeOffset
                    if !flushAtomicBatch(safeOffset: checkpointOffset, finalStatus: "in_progress", v18Done: nil, revDone: nil) {
                        return makeAudit(completed: false, remaining: remainingFiles)
                    }
                }
                return makeAudit(completed: false, remaining: remainingFiles)
            }

            var hadTruncatedTrailingLine = compact && (!pending.isEmpty || damagedRecord ||
                reassemblers.values.contains { $0.pending > 0 })
            if !compact {
                autoreleasepool {
                    let trailingFrames = decodedFrames(in: pending, reassemblers: &reassemblers,
                                                       requireWireCRCForRevisions: ownerConfirmed)
                    let trimmedPending = pending.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }
                    hadTruncatedTrailingLine = !trimmedPending.isEmpty
                        && (try? JSONSerialization.jsonObject(with: pending)) == nil
                    accept(trailingFrames)
                    if !hadTruncatedTrailingLine && reassemblers.values.allSatisfy({ $0.pending == 0 }) {
                        promoteSafeCounters()
                    }
                }
            }
            // A valid final JSON mirror/marker need not produce a frame.
            let ownerTrailingJSONInvalid: Bool = ownerConfirmed && !pending.allSatisfy {
                $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0A
            } && (try? JSONSerialization.jsonObject(with: pending)) == nil
            let ownerWireIncomplete = ownerConfirmed && (
                ownerTrailingJSONInvalid || reassemblers.values.contains { $0.pending != 0 }
            )
            // An open fragment is not a completed file. Resume at the last
            // durable boundary where every channel's reassembler was empty.
            let fragmentOpen = !compact && reassemblers.values.contains { $0.pending != 0 }
            let replayIncomplete = hadTruncatedTrailingLine || fragmentOpen || ownerWireIncomplete
            if replayIncomplete { partialFiles.append(filename) }
            if sawUntaggedNonV18Revision || currentEntry.unattributedRecords > 0 || pendingUnattributedSafe > 0 {
                skippedUntaggedFiles.append(filename)
            }

            var fresh = file
            fresh.removeAllCachedResourceValues()
            let after = try fresh.resourceValues(forKeys: keys)
            let afterSize = after.fileSize ?? Int(candidate.fileSize)
            let afterMod = after.contentModificationDate ?? candidate.modified
            let unchanged = signature(size: afterSize, modified: afterMod) == candidate.fingerprint
            let fileStable = unchanged && !replayIncomplete
            if !unchanged && !replayIncomplete {
                partialFiles.append(filename)
            }

            let totalUnattrInFile = currentEntry.unattributedRecords + pendingUnattributedSafe
            let v18NowComplete = needV18 ? fileStable : true
            let revNowComplete: Bool
            let finalStatus: String
            if !fileStable {
                revNowComplete = false
                finalStatus = "partial"
            } else if resolvedSource != nil {
                revNowComplete = fileFailedTx == 0 && !ownerWireIncomplete
                finalStatus = revNowComplete ? "completed" : "partial"
            } else if totalUnattrInFile > 0 {
                revNowComplete = false
                finalStatus = "isolated_unattributed"
            } else {
                revNowComplete = true
                finalStatus = "completed_v18_only"
            }

            var completionMetaKeys: [(key: String, fingerprint: String)] = []
            if fileStable {
                if needV18 {
                    completionMetaKeys.append((key: key, fingerprint: candidate.fingerprint))
                }
                if effectiveNeedRevisions, resolvedSource != nil, fileFailedTx == 0, !ownerWireIncomplete {
                    completionMetaKeys.append((key: revKey, fingerprint: candidate.fingerprint))
                }
            }

            let finalOffset = fileStable && !ownerWireIncomplete ? Int64(afterSize) : lastSafeOffset
            if !flushAtomicBatch(
                safeOffset: finalOffset,
                finalStatus: finalStatus,
                v18Done: v18NowComplete,
                revDone: revNowComplete,
                completionMetaKeys: completionMetaKeys
            ) {
                return makeAudit(completed: false, remaining: remainingFiles)
            }

            filesProcessed += 1
        }

        if rebuildOpticalBeforeReturn {
            for src in opticalSourcesToRebuild.sorted() {
                guard shouldContinue() else {
                    return makeAudit(completed: false, remaining: 0)
                }
                _ = try database.ensureOpticalRespiratoryBurstsCurrent(source: src)
            }
        }
        return makeAudit(completed: true, remaining: 0)
    }

    static func read(directory: URL, now: Date = Date(), maxAgeSeconds: TimeInterval? = 7 * 86400) -> [V18Sample] {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        )) ?? []
        var window = ReplayWindow()
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where CaptureRecord.supports(file) {
            if let maxAgeSeconds,
               let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified < now.addingTimeInterval(-maxAgeSeconds) {
                continue
            }
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let compact = file.pathExtension == CaptureRecord.fileExtension
            if compact {
                guard (try? handle.read(upToCount: CaptureRecord.fileHeader.count)) == CaptureRecord.fileHeader else {
                    continue
                }
            }
            var pending = Data()
            var damaged = false
            var reassemblers: [String: FrameReassembler] = [:]
            while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                pending.append(chunk)
                var start = pending.startIndex
                while start < pending.endIndex, let frames = nextFrames(
                    in: pending, offset: &start, compact: compact, reassemblers: &reassemblers, damaged: &damaged
                ) {
                    for sample in frames.compactMap({ V18Decoder.decode($0) }) { window.insert(sample) }
                }
                if start != pending.startIndex { pending.removeSubrange(pending.startIndex..<start) }
                if !compact && pending.count > 1024 * 1024 { pending.removeAll() }
            }
            if compact {
                var start = pending.startIndex
                while start < pending.endIndex, let frames = nextFrames(
                    in: pending, offset: &start, compact: true, reassemblers: &reassemblers, damaged: &damaged, atEOF: true
                ) {
                    for sample in frames.compactMap({ V18Decoder.decode($0) }) { window.insert(sample) }
                }
            } else {
                for sample in decodedFrames(in: pending, reassemblers: &reassemblers).compactMap({ V18Decoder.decode($0) }) {
                    window.insert(sample)
                }
            }
        }
        return window.result
    }
}

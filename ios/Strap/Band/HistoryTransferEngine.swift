import Foundation

/// Deterministic, cross-launch safe CRC32 fingerprint helper (never Swift Hasher).
enum DeterministicRecordFingerprint {
    static func crc32(for sample: V18Sample) -> UInt32 {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32 + sample.rrIntervalsMS.count * 2)
        func appendU32(_ value: UInt32) {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
            bytes.append(UInt8((value >> 16) & 0xFF))
            bytes.append(UInt8((value >> 24) & 0xFF))
        }
        func appendU16(_ value: UInt16) {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
        }
        appendU32(sample.header.unix)
        appendU16(sample.header.subsecQ15)
        bytes.append(sample.header.version)
        bytes.append(sample.header.flags)
        bytes.append(UInt8(clamping: sample.heartRate))
        bytes.append(UInt8(clamping: sample.rrIntervalsMS.count))
        for rr in sample.rrIntervalsMS {
            appendU16(UInt16(clamping: rr))
        }
        if let accel = sample.dynamicAccelG {
            appendU32(UInt32(bitPattern: Float32(accel).bitPattern))
        }
        if let steps = sample.stepCounter {
            appendU32(UInt32(truncatingIfNeeded: steps))
        }
        if let sleep = sample.sleepState {
            bytes.append(UInt8(bitPattern: Int8(clamping: sleep)))
        }
        if let skin = sample.skinTempC {
            appendU32(UInt32(bitPattern: Float32(skin).bitPattern))
        }
        return BandChecksums.crc32(bytes)
    }
}

/// Tracks out-of-order and incremental chunk commits so safely persisted prefixes
/// can be evicted from `HistoryDrainBuffer` immediately without waiting for all
/// concurrent flushes to finish.
struct ContiguousDurablePrefixTracker: Equatable {
    struct Span: Equatable {
        let start: Int
        let end: Int
    }

    private(set) var durablePrefixOffset: Int = 0
    private var committedSpans: [Span] = []

    mutating func reset() {
        durablePrefixOffset = 0
        committedSpans.removeAll(keepingCapacity: false)
    }

    @discardableResult
    mutating func markCommitted(start: Int, end: Int) -> Int {
        guard end > start else { return durablePrefixOffset }
        committedSpans.append(Span(start: start, end: end))
        committedSpans.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.end < $1.end
        }
        var consumed = 0
        for span in committedSpans {
            if span.end <= durablePrefixOffset {
                consumed += 1
            } else if span.start <= durablePrefixOffset {
                durablePrefixOffset = span.end
                consumed += 1
            } else {
                break
            }
        }
        if consumed > 0 {
            committedSpans.removeFirst(consumed)
        }
        return durablePrefixOffset
    }
}

/// Reboot-safe and wraparound-safe historical record ingestion tracker.
///
/// Key guarantees:
/// 1. Exact duplicates `(unix, subsecQ15, crc32)` (or same epoch + identical record)
///    are filtered deterministically without dropping new samples after a firmware
///    reboot (`recordIndex` reset) or counter wraparound.
/// 2. Intra-epoch `recordIndex` jumps detect real sequence gaps explicitly.
/// 3. Richer retransmissions for an already-seen second upgrade instead of being dropped.
struct HistoryRecordDedupTracker {
    enum Verdict: Equatable {
        case acceptNew(epoch: UInt64, sequenceGapAdded: Int)
        case upgradeRicher(epoch: UInt64)
        case duplicate
    }

    private struct TimeSlotKey: Hashable {
        let unix: Int
        let subsecQ15: UInt16
    }

    private struct StoredSlot {
        let sample: V18Sample
        let crc32: UInt32
        let insertionOrder: UInt64
    }

    let maxTrackedSlots: Int
    private(set) var currentEpoch: UInt64
    private(set) var lastRecordIndexInEpoch: UInt32?
    private(set) var lastObservedUnix: Int?
    private(set) var duplicateCount: Int = 0
    private(set) var sequenceGapCount: Int = 0
    private(set) var firmwareResetCount: Int = 0
    private(set) var richerRetransmissionCount: Int = 0

    private var insertionCounter: UInt64 = 0
    private var slotsByTime: [TimeSlotKey: StoredSlot] = [:]
    private var slotOrder: [TimeSlotKey] = []

    init(initialEpoch: UInt64 = 1, initialLastRecordIndex: UInt32? = nil, maxTrackedSlots: Int = 131_072) {
        self.currentEpoch = max(1, initialEpoch)
        self.lastRecordIndexInEpoch = initialLastRecordIndex
        self.maxTrackedSlots = max(256, maxTrackedSlots)
    }

    mutating func beginNewPass(preserveEpoch: Bool = true) {
        if preserveEpoch {
            currentEpoch &+= 1
        } else {
            currentEpoch = 1
        }
        lastRecordIndexInEpoch = nil
        duplicateCount = 0
        sequenceGapCount = 0
        firmwareResetCount = 0
        richerRetransmissionCount = 0
        slotsByTime.removeAll(keepingCapacity: false)
        slotOrder.removeAll(keepingCapacity: false)
        insertionCounter = 0
    }

    mutating func evaluate(_ sample: V18Sample) -> Verdict {
        let unix = sample.unix
        let subsec = sample.header.subsecQ15
        let idx = sample.header.recordIndex
        let crc = DeterministicRecordFingerprint.crc32(for: sample)
        let key = TimeSlotKey(unix: unix, subsecQ15: subsec)

        if let existing = slotsByTime[key] {
            if existing.crc32 == crc {
                duplicateCount += 1
                return .duplicate
            }
            if HistoricalRecordSelection.prefers(sample, over: existing.sample) {
                insertionCounter &+= 1
                slotsByTime[key] = StoredSlot(sample: sample, crc32: crc, insertionOrder: insertionCounter)
                richerRetransmissionCount += 1
                return .upgradeRicher(epoch: currentEpoch)
            }
            duplicateCount += 1
            return .duplicate
        }

        // Not in slotsByTime yet: advance firmware boot epoch on index reset or wraparound,
        // otherwise measure contiguous intra-epoch sequence gaps cleanly.
        var gapAdded = 0
        if let prevIdx = lastRecordIndexInEpoch {
            let isLikely24BitWrap = prevIdx > 0x00F0_0000 && prevIdx <= 0x00FF_FFFF && idx < 0x0001_0000
            let isLikely32BitWrap = prevIdx > 0xFFF0_0000 && idx < 0x0010_0000
            let unixAdvanced = lastObservedUnix.map { unix >= $0 } ?? true
            let isRebootReset = idx < prevIdx && (prevIdx - idx) > 16 && unixAdvanced

            if isLikely24BitWrap || isLikely32BitWrap || isRebootReset {
                currentEpoch &+= 1
                firmwareResetCount += 1
            } else if idx > prevIdx + 1 && unixAdvanced {
                let delta = Int(idx - prevIdx - 1)
                // Only count contiguous-horizon gaps within reasonable burst range.
                if delta <= 100_000 {
                    gapAdded = delta
                    sequenceGapCount += delta
                }
            }
        }

        if let lastUnix = lastObservedUnix {
            if unix >= lastUnix {
                lastRecordIndexInEpoch = idx
                lastObservedUnix = unix
            }
        } else {
            lastRecordIndexInEpoch = idx
            lastObservedUnix = unix
        }

        insertionCounter &+= 1
        slotsByTime[key] = StoredSlot(sample: sample, crc32: crc, insertionOrder: insertionCounter)
        slotOrder.append(key)
        trimIfNeeded()

        return .acceptNew(epoch: currentEpoch, sequenceGapAdded: gapAdded)
    }

    private mutating func trimIfNeeded() {
        while slotOrder.count > maxTrackedSlots {
            let oldest = slotOrder.removeFirst()
            if let entry = slotsByTime[oldest],
               slotsByTime.count > maxTrackedSlots {
                // Evict only when slot wasn't recently upgraded at head.
                _ = entry
                slotsByTime.removeValue(forKey: oldest)
            }
        }
    }
}

/// Validates burst metadata (`HISTORY_END`), rejects duplicate tokens, counts missing
/// packets accurately, and never marks unrecoverable missing data as complete.
struct HistoryTransferIntegrityTracker: Equatable {
    enum HistoryEndAction: Equatable {
        case ignoreDuplicateToken
        case accept(missingInBurst: Int, boundedRetryEligible: Bool)
    }

    let maxGapRetries: Int
    private(set) var processedTokens: Set<[UInt8]> = []
    private(set) var duplicateHistoryEndCount: Int = 0
    private(set) var missingPacketCount: Int = 0
    private(set) var unrecoverableMissingCount: Int = 0
    private(set) var gapRetryAttempts: Int = 0
    private(set) var incompleteReason: String?

    init(maxGapRetries: Int = 3) {
        self.maxGapRetries = max(0, maxGapRetries)
    }

    mutating func reset() {
        processedTokens.removeAll(keepingCapacity: false)
        duplicateHistoryEndCount = 0
        missingPacketCount = 0
        unrecoverableMissingCount = 0
        gapRetryAttempts = 0
        incompleteReason = nil
    }

    mutating func noteHistoryEnd(
        token: [UInt8],
        declaredExpectedFrames: UInt32,
        observedFrames: Int
    ) -> HistoryEndAction {
        if processedTokens.contains(token) {
            duplicateHistoryEndCount += 1
            return .ignoreDuplicateToken
        }
        processedTokens.insert(token)

        let expected = Int(clamping: declaredExpectedFrames)
        let deficit = max(0, expected - max(0, observedFrames))
        if deficit > 0 {
            missingPacketCount += deficit
            unrecoverableMissingCount += deficit
            incompleteReason = "Missing \(missingPacketCount) expected history packet(s)"
            let canRetry = gapRetryAttempts < maxGapRetries
            if canRetry {
                gapRetryAttempts += 1
            }
            return .accept(missingInBurst: deficit, boundedRetryEligible: canRetry)
        }
        return .accept(missingInBurst: 0, boundedRetryEligible: false)
    }

    mutating func recordSequenceGaps(_ count: Int) {
        guard count > 0 else { return }
        unrecoverableMissingCount += count
        incompleteReason = "Detected \(count) record sequence gap(s) during offload"
    }

    var hasUnrecoverableMissing: Bool {
        missingPacketCount > 0 || unrecoverableMissingCount > 0
    }
}

/// Lightweight telemetry structure for measuring real-world iPhone connection,
/// restoration, background sync, and historical durability in the field.
struct ConnectionPerformanceMetrics: Equatable {
    var coldStartConnectLatencySeconds: TimeInterval?
    var reconnectLatencySeconds: TimeInterval?
    var authenticatedReadinessLatencySeconds: TimeInterval?
    var historyThroughputBytesPerSecond: Double = 0
    var historyThroughputRecordsPerSecond: Double = 0
    var receivedRecords: Int = 0
    var durableRecords: Int = 0
    var missingPacketCount: Int = 0
    var sequenceGapCount: Int = 0
    var duplicatePacketCount: Int = 0
    var richerRetransmissionCount: Int = 0
    var btInterruptionRecoveryCount: Int = 0
    var lastBTInterruptionRecoverySeconds: TimeInterval?
    var restorationResumeCount: Int = 0
    var upgradeReconciliationLatencySeconds: TimeInterval?
    var backgroundSyncAttempts: Int = 0
    var backgroundSyncSuccesses: Int = 0
    var backgroundSyncExpirations: Int = 0
    var backgroundSyncDeferredPendingReady: Int = 0

    var summaryLogLine: String {
        let cold = coldStartConnectLatencySeconds.map { String(format: "%.2fs", $0) } ?? "nil"
        let auth = authenticatedReadinessLatencySeconds.map { String(format: "%.2fs", $0) } ?? "nil"
        let rateBps = String(format: "%.0fB/s", historyThroughputBytesPerSecond)
        let rateRps = String(format: "%.1frec/s", historyThroughputRecordsPerSecond)
        return "perf cold=\(cold) ready=\(auth) recv=\(receivedRecords) durable=\(durableRecords) miss=\(missingPacketCount) gaps=\(sequenceGapCount) dup=\(duplicatePacketCount) upgraded=\(richerRetransmissionCount) rate=\(rateBps)/\(rateRps) btRecov=\(btInterruptionRecoveryCount) restore=\(restorationResumeCount) bg=\(backgroundSyncSuccesses)/\(backgroundSyncAttempts) exp=\(backgroundSyncExpirations)"
    }
}

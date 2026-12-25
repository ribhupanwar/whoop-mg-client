import CryptoKit
import Darwin
import Foundation

/// Exact, bit-level canonical record digest with explicit optional presence tags.
/// Uses SHA-256 (cross-launch stable, never Swift Hasher, never lossy Float32 casts).
enum CanonicalRecordDigest {
    static func digest64(for sample: V18Sample) -> UInt64 {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(128 + sample.rrIntervalsMS.count * 2)

        func appendU8(_ value: UInt8) { bytes.append(value) }
        func appendU16(_ value: UInt16) {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
        }
        func appendU32(_ value: UInt32) {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
            bytes.append(UInt8((value >> 16) & 0xFF))
            bytes.append(UInt8((value >> 24) & 0xFF))
        }
        func appendU64(_ value: UInt64) {
            for shift in stride(from: 0, to: 64, by: 8) {
                bytes.append(UInt8((value >> shift) & 0xFF))
            }
        }
        func appendOptInt(_ value: Int?) {
            if let v = value {
                appendU8(1)
                appendU64(UInt64(bitPattern: Int64(v)))
            } else {
                appendU8(0)
            }
        }
        func appendOptUInt8(_ value: UInt8?) {
            if let v = value { appendU8(1); appendU8(v) } else { appendU8(0) }
        }
        func appendOptDouble(_ value: Double?) {
            if let v = value {
                appendU8(1)
                appendU64(v.bitPattern)
            } else {
                appendU8(0)
            }
        }

        // Fixed header + physiological payload
        appendU8(UInt8(truncatingIfNeeded: sample.header.version))
        appendU8(UInt8(truncatingIfNeeded: sample.header.flags))
        appendU32(sample.header.unix)
        appendU16(UInt16(truncatingIfNeeded: sample.header.subsecQ15))
        appendU64(UInt64(bitPattern: Int64(sample.heartRate)))

        appendU32(UInt32(sample.rrIntervalsMS.count))
        for rr in sample.rrIntervalsMS {
            appendU64(UInt64(bitPattern: Int64(rr)))
        }

        appendOptDouble(sample.dynamicAccelG)
        appendOptDouble(sample.gravityXG)
        appendOptDouble(sample.gravityYG)
        appendOptDouble(sample.gravityZG)
        appendOptInt(sample.stepCounter)
        appendOptInt(sample.stepCadence)
        appendOptInt(sample.activityClass)
        appendOptDouble(sample.skinTempC)
        appendOptDouble(sample.tempAux1C)
        appendOptDouble(sample.tempAux2C)
        appendOptInt(sample.sleepStateByte)
        appendOptInt(sample.sleepState)
        appendOptInt(sample.cardiacFlags)
        appendOptInt(sample.hrQualityFlags)
        appendOptInt(sample.spo2CandidateRaw)
        appendOptInt(sample.spo2CandidatePct)
        appendU8(sample.spo2CandidateKind == .pct ? 1 : (sample.spo2CandidateKind == .saturated ? 2 : (sample.spo2CandidateKind == .diagnostic ? 3 : 0)))
        appendOptDouble(sample.signalQualityLogVariance)
        appendOptInt(sample.psnrB)
        appendOptInt(sample.psnrA)
        appendU8(sample.rrPaddingValid ? 1 : 0)
        appendOptInt(sample.nativeRespRateRPM)
        appendOptInt(sample.heartRateAlt)
        appendOptInt(sample.statusWord)
        appendOptInt(sample.statusWord1)
        appendOptInt(sample.statusWord2)
        appendOptInt(sample.rrDeclaredCount)
        appendOptInt(sample.rrInvalidSlotMask)
        if let aux = sample.auxiliaryDiagnostics {
            appendU8(1)
            for offset in V18AuxiliaryDiagnostics.offsets {
                appendOptInt(aux.rawByte(at: offset))
            }
        } else {
            appendU8(0)
        }

        let digest = SHA256.hash(data: Data(bytes))
        var out: UInt64 = 0
        for (idx, b) in digest.prefix(8).enumerated() {
            out |= UInt64(b) << (idx * 8)
        }
        return out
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

/// Compact quality signature matching `HistoricalRecordSelection.prefers(_:over:)`
/// without retaining full duplicate `V18Sample` copies in RAM across large backfills.
struct SlotQualitySignature: Equatable {
    let recordIndex: UInt32
    let digest64: UInt64
    let hrValid: Bool
    let isZeroHR: Bool
    let auxRichness: Int
    let validRRCount: Int
    let invalidRRCount: Int
    let hasMotion: Bool
    let hasValidOxygen: Bool

    init(_ sample: V18Sample, digest64: UInt64) {
        self.recordIndex = sample.header.recordIndex
        self.digest64 = digest64
        self.hrValid = (V18Decoder.minHR...V18Decoder.maxHR).contains(sample.heartRate)
        self.isZeroHR = sample.heartRate == 0
        self.auxRichness = (sample.dynamicAccelG != nil ? 1 : 0)
            + (sample.stepCadence != nil ? 1 : 0)
            + (sample.skinTempC != nil ? 1 : 0)
        let validRR = sample.rrIntervalsMS.filter {
            (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0)
        }.count
        self.validRRCount = validRR
        self.invalidRRCount = sample.rrIntervalsMS.count - validRR
        self.hasMotion = sample.dynamicAccelG != nil
        self.hasValidOxygen = sample.wearing && sample.spo2CandidateKind == .pct
            && sample.spo2CandidatePct.map { (V18Decoder.spo2CandidateMin...V18Decoder.spo2CandidateMax).contains($0) } == true
    }

    func prefersCandidate(_ candidate: SlotQualitySignature) -> Bool {
        if candidate.hrValid != hrValid { return candidate.hrValid }
        if candidate.isZeroHR && isZeroHR {
            if candidate.auxRichness != auxRichness { return candidate.auxRichness > auxRichness }
        }
        if candidate.validRRCount != validRRCount { return candidate.validRRCount > validRRCount }
        if candidate.invalidRRCount != invalidRRCount { return candidate.invalidRRCount < invalidRRCount }
        if candidate.hasMotion != hasMotion { return candidate.hasMotion }
        if candidate.hasValidOxygen != hasValidOxygen { return candidate.hasValidOxygen }
        if candidate.recordIndex != recordIndex { return candidate.recordIndex < recordIndex }
        return false
    }
}

/// A sequence index is shared by historical revisions, but a frame's
/// identity includes the revision and full payload. Time bounds prevent using
/// a durable record from another occurrence of the same sequence index.
struct HistorySequenceWindow: Equatable, Codable {
    let lowerUnix: Int
    let upperUnix: Int
    var expectedArchiveUnix: Int? = nil
    var expectedArchiveSubsecQ15: Int? = nil
    var lowerSubsecQ15: Int? = nil
    var upperSubsecQ15: Int? = nil
    // A mixed R26 -> R18 gap can span two observed subsecond values.
    // This second is only a lookup key for previously committed evidence.
    // It cannot qualify a loose capture or predict the missing sample's phase.
    var mixedRevisionEvidenceUnix: Int? = nil

    func matchesArchive(unix: Int, subsecQ15: Int) -> Bool {
        expectedArchiveUnix == unix && expectedArchiveSubsecQ15 == subsecQ15 && contains(unix)
    }
    func contains(_ unix: Int) -> Bool { lowerUnix < unix && unix < upperUnix }

    func containsLive(unix: Int, subsecQ15: Int, sameSlotRetransmission: Bool) -> Bool {
        guard let lowerSubsecQ15, let upperSubsecQ15 else { return contains(unix) }
        let lower = (lowerUnix, lowerSubsecQ15)
        let upper = (upperUnix, upperSubsecQ15)
        let time = (unix, subsecQ15)
        return time < upper && (time > lower || (sameSlotRetransmission && time == lower))
    }
}

struct HistoryBurstReceipt: Codable {
    let device: String
    let link: UUID
    let capture: String
    let end: Data
    let frameDigests: [Data]
    let epoch: UInt64
    let gaps: [UInt32: HistorySequenceWindow]
    let unboundedGaps: Bool

    static func frameCount(in end: Data) -> Int? {
        guard end.count >= 21, end[0] == BandPacket.metadata, end[2] == BandPacket.historyEnd else { return nil }
        return Int(end[9]) | (Int(end[10]) << 8) | (Int(end[11]) << 16) | (Int(end[12]) << 24)
    }
}

/// Reboot-safe, wraparound-safe, and cross-version sequence-aware deduplication tracker.
///
/// Uses an O(1) circular ring array (`ringKeys`) instead of `Array.removeFirst()`,
/// tracks resolved sequence gaps per epoch so delayed/out-of-order packets clear
/// temporary gaps cleanly, and avoids storing duplicate full `V18Sample` values.
struct HistoryRecordDedupTracker: Equatable {
    enum Verdict: Equatable {
        case acceptNew(epoch: UInt64, resolvedPreviousGap: Bool)
        case upgradeRicher(epoch: UInt64)
        case duplicate
    }

    struct TimeSlotKey: Hashable, Comparable {
        let unix: Int
        let subsecQ15: UInt16

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.unix, lhs.subsecQ15) < (rhs.unix, rhs.subsecQ15)
        }
    }

    struct GapKey: Hashable {
        let epoch: UInt64
        let recordIndex: UInt32
    }

    let maxTrackedSlots: Int
    private(set) var deviceIdentifier: String?
    private(set) var currentEpoch: UInt64
    private(set) var highestRecordIndexInEpoch: UInt32?
    var lastObservedUnix: Int? { lastObservedTime?.unix }
    private(set) var duplicateCount: Int = 0
    private(set) var firmwareResetCount: Int = 0
    private(set) var richerRetransmissionCount: Int = 0
    private(set) var recoveredGapCount: Int = 0
    private(set) var openSequenceGaps: Set<GapKey> = []
    private(set) var gapWindows: [GapKey: HistorySequenceWindow] = [:]
    private(set) var exceededSequenceGapBudget = false
    private var lastObservedTime: TimeSlotKey?
    private var sequenceEpochStart: TimeSlotKey?
    private var frontierTime: TimeSlotKey?
    private var frontierRevision: Int?
    private var revisionFrontiers: [Int: UInt32] = [:]
    private static let maximumTrackedGaps = 8192

    var sequenceGapCount: Int { openSequenceGaps.count + (exceededSequenceGapBudget ? 1 : 0) }

    private var slotsByTime: [TimeSlotKey: SlotQualitySignature] = [:]
    private var ringKeys: [TimeSlotKey?]
    private var ringCursor: Int = 0

    init(
        deviceIdentifier: String? = nil,
        initialEpoch: UInt64 = 1,
        initialLastRecordIndex: UInt32? = nil,
        maxTrackedSlots: Int = 65_536
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.currentEpoch = max(1, initialEpoch)
        self.highestRecordIndexInEpoch = initialLastRecordIndex
        self.maxTrackedSlots = max(256, maxTrackedSlots)
        self.ringKeys = [TimeSlotKey?](repeating: nil, count: self.maxTrackedSlots)
    }

    mutating func beginNewPass(deviceIdentifier: String? = nil, preserveEpoch: Bool = true) {
        let deviceChanged = deviceIdentifier != self.deviceIdentifier && (deviceIdentifier != nil || self.deviceIdentifier != nil)
        self.deviceIdentifier = deviceIdentifier
        if !preserveEpoch || deviceChanged {
            currentEpoch = 1
        } else {
            currentEpoch &+= 1
        }
        highestRecordIndexInEpoch = nil
        lastObservedTime = nil
        sequenceEpochStart = nil
        duplicateCount = 0
        firmwareResetCount = 0
        richerRetransmissionCount = 0
        recoveredGapCount = 0
        openSequenceGaps.removeAll(keepingCapacity: false)
        exceededSequenceGapBudget = false
        gapWindows.removeAll(keepingCapacity: false)
        revisionFrontiers.removeAll(keepingCapacity: false)
        frontierTime = nil
        frontierRevision = nil
        slotsByTime.removeAll(keepingCapacity: false)
        ringKeys = [TimeSlotKey?](repeating: nil, count: maxTrackedSlots)
        ringCursor = 0
    }

    private func startsNewSequenceEpoch(recordIndex idx: UInt32, revision: Int, time: TimeSlotKey) -> Bool {
        guard let previous = revisionFrontiers[revision],
              lastObservedTime.map({ time >= $0 }) ?? true,
              idx < previous else { return false }
        let wrap24 = previous > 0x00F0_0000 && previous <= 0x00FF_FFFF && idx < 0x0001_0000
        let wrap32 = previous > 0xFFF0_0000 && idx < 0x0010_0000
        return wrap24 || wrap32 || previous - idx > 32
    }

    /// All revisions share the gap cursor. Only a drop within a revision can
    /// establish a reset, and frames predating that reset cannot affect its epoch.
    @discardableResult
    mutating func observeGlobalSequenceHeader(
        recordIndex idx: UInt32, unix: Int, revision: Int = 18, subsecQ15: Int = 0
    ) -> Bool {
        observeSequenceHeader(recordIndex: idx, revision: revision,
            time: TimeSlotKey(unix: unix, subsecQ15: UInt16(truncatingIfNeeded: subsecQ15)))
    }

    private mutating func observeSequenceHeader(recordIndex idx: UInt32, revision: Int, time: TimeSlotKey) -> Bool {
        let unix = time.unix
        if let sequenceEpochStart, time < sequenceEpochStart { return false }
        if startsNewSequenceEpoch(recordIndex: idx, revision: revision, time: time) {
            currentEpoch &+= 1
            firmwareResetCount += 1
            sequenceEpochStart = time
            highestRecordIndexInEpoch = nil
            frontierTime = nil
            frontierRevision = nil
            revisionFrontiers.removeAll(keepingCapacity: true)
        }

        let gap = GapKey(epoch: currentEpoch, recordIndex: idx)
        // A decodable retransmission can reuse an existing V18 slot. At an
        // epoch boundary that slot could belong to the earlier epoch.
        let sameSlotRetransmission = revision == 18 && time != sequenceEpochStart && slotsByTime[time] != nil
        let recovered = gapWindows[gap]?.containsLive(
            unix: unix, subsecQ15: Int(time.subsecQ15), sameSlotRetransmission: sameSlotRetransmission
        ) == true && resolveGap(gap)

        if let high = highestRecordIndexInEpoch, idx > high, idx - high > 1 {
            let delta = Int(idx - high - 1)
            if delta > 4_096 || delta > Self.maximumTrackedGaps - openSequenceGaps.count {
                exceededSequenceGapBudget = true
            } else {
                for index in (high + 1)..<idx {
                    let key = GapKey(epoch: currentEpoch, recordIndex: index)
                    openSequenceGaps.insert(key)
                    if let frontierTime, frontierTime < time {
                        let alignedSeconds = unix - frontierTime.unix == Int(idx - high)
                        let sameCadence = alignedSeconds && frontierTime.subsecQ15 == time.subsecQ15
                        let mixedPhase = alignedSeconds && !sameCadence
                            && frontierRevision == 26 && revision == 18
                        let second = frontierTime.unix + Int(index - high)
                        gapWindows[key] = HistorySequenceWindow(
                            lowerUnix: frontierTime.unix, upperUnix: unix,
                            expectedArchiveUnix: sameCadence ? second : nil,
                            expectedArchiveSubsecQ15: sameCadence ? Int(time.subsecQ15) : nil,
                            lowerSubsecQ15: Int(frontierTime.subsecQ15),
                            upperSubsecQ15: Int(time.subsecQ15),
                            mixedRevisionEvidenceUnix: mixedPhase ? second : nil
                        )
                    }
                }
            }
        }
        if highestRecordIndexInEpoch.map({ idx > $0 }) ?? true {
            highestRecordIndexInEpoch = idx
            frontierTime = time
            frontierRevision = revision
        }
        revisionFrontiers[revision] = max(revisionFrontiers[revision] ?? idx, idx)
        lastObservedTime = max(lastObservedTime ?? time, time)
        return recovered
    }

    @discardableResult
    mutating func resolveGap(_ key: GapKey) -> Bool {
        guard openSequenceGaps.remove(key) != nil else { return false }
        gapWindows[key] = nil
        recoveredGapCount += 1
        return true
    }

    mutating func evaluate(_ sample: V18Sample) -> Verdict {
        let unix = sample.unix
        let subsec = sample.header.subsecQ15
        let idx = sample.header.recordIndex
        let digest = CanonicalRecordDigest.digest64(for: sample)
        let candidateSig = SlotQualitySignature(sample, digest64: digest)
        let key = TimeSlotKey(unix: unix, subsecQ15: UInt16(truncatingIfNeeded: subsec))

        let wasGap = observeSequenceHeader(recordIndex: idx, revision: sample.header.version, time: key)

        if let existing = slotsByTime[key] {
            if existing.digest64 == digest {
                duplicateCount += 1
                return .duplicate
            }
            if existing.prefersCandidate(candidateSig) {
                slotsByTime[key] = candidateSig
                richerRetransmissionCount += 1
                return .upgradeRicher(epoch: currentEpoch)
            }
            duplicateCount += 1
            return .duplicate
        }

        if let evicted = ringKeys[ringCursor] {
            slotsByTime.removeValue(forKey: evicted)
        }
        ringKeys[ringCursor] = key
        ringCursor = (ringCursor + 1) % maxTrackedSlots
        slotsByTime[key] = candidateSig

        return .acceptNew(epoch: currentEpoch, resolvedPreviousGap: wasGap)
    }

    var openGapSummary: String? {
        if exceededSequenceGapBudget { return "sequence gap budget exceeded" }
        guard !openSequenceGaps.isEmpty else { return nil }
        let sorted = openSequenceGaps.sorted {
            if $0.epoch != $1.epoch { return $0.epoch < $1.epoch }
            return $0.recordIndex < $1.recordIndex
        }
        let sampleList = sorted.prefix(8).map { "e\($0.epoch):#\($0.recordIndex)" }.joined(separator: ",")
        return sorted.count > 8 ? "\(sampleList),+\(sorted.count - 8)" : sampleList
    }
}

/// A single, explicit classification policy for CRC-validated frames on the
/// historical data route. Archived records, hardware events, console logs and
/// Puffin events are known contributors to HISTORY_END. Live/control traffic
/// is never counted. Unclassified traffic is retained as diagnostic evidence,
/// but cannot authorize destructive trim ACKs without protocol validation.
struct HistoryBurstFrameAccounting {
    private enum Role {
        case archived, excluded, unclassified
    }

    private static func role(for type: UInt8) -> Role {
        switch type {
        case BandPacket.historicalData, BandPacket.hardwareEvent,
             BandPacket.consoleLog, BandPacket.puffinEventsFromStrap:
            return .archived
        case BandPacket.command, BandPacket.commandResponse,
             BandPacket.puffinCommandResponse, BandPacket.realtimeData,
             BandPacket.realtimeRawData, BandPacket.realtimeImuStream,
             BandPacket.metadata:
            return .excluded
        default:
            // Including 0x34 until its membership in a declared history
            // burst is established by physical protocol evidence.
            return .unclassified
        }
    }

    struct Evidence {
        let hasScopedBurst: Bool
        let archivedTypeCounts: [UInt8: Int]
        let unclassifiedTypeCounts: [UInt8: Int]
        let distinctFrames: Int
        let frameDigests: [Data]
        let isBareEnd: Bool
        let v18Frames: Set<Data>

        var historicalRecords: Int { archivedTypeCounts[BandPacket.historicalData, default: 0] }
        var hardwareEvents: Int { archivedTypeCounts[BandPacket.hardwareEvent, default: 0] }
        var consoleLogs: Int { archivedTypeCounts[BandPacket.consoleLog, default: 0] }
        var puffinEvents: Int { archivedTypeCounts[BandPacket.puffinEventsFromStrap, default: 0] }
        var total: Int { archivedTypeCounts.values.reduce(0, +) }
        var unclassifiedFrames: Int { unclassifiedTypeCounts.values.reduce(0, +) }
        var candidateTotal: Int { total + unclassifiedFrames }
        var typeSummary: String {
            "archived=\(HistoryBurstFrameAccounting.describe(archivedTypeCounts)) " +
            "unclassified=\(HistoryBurstFrameAccounting.describe(unclassifiedTypeCounts))"
        }
    }

    static func describe(_ counts: [UInt8: Int]) -> String {
        counts.keys.sorted().map { type in
            String(format: "0x%02X:%d", Int(type), counts[type, default: 0])
        }.joined(separator: ",")
    }

    private static let maximumFrames = 8192
    private(set) var hasOpenBurst = false
    private var boundaryInvalid = false
    private var hasUnscopedPayload = false
    // Completion also needs to reject historical data received without START.
    var hasUnsealedEvidence: Bool { hasOpenBurst || boundaryInvalid }
    private var candidateCount = 0
    private var archivedTypeCounts: [UInt8: Int] = [:]
    private var unclassifiedTypeCounts: [UInt8: Int] = [:]
    private var identities: Set<SHA256.Digest> = []
    private var v18Frames: Set<Data> = []

    mutating func begin() {
        // A nested START must not erase an unsealed payload, including
        // unclassified evidence, and make its replacement suffix look valid.
        let interrupted = boundaryInvalid || (hasOpenBurst && candidateCount > 0)
        self = Self()
        hasOpenBurst = true
        boundaryInvalid = interrupted
    }

    @discardableResult
    mutating func observe(_ inner: [UInt8], onDataCharacteristic: Bool) -> Bool {
        guard onDataCharacteristic, let type = inner.first else { return false }
        let role = Self.role(for: type)
        guard hasOpenBurst else {
            switch role {
            case .archived, .unclassified: hasUnscopedPayload = true
            case .excluded: break
            }
            if type == BandPacket.historicalData { boundaryInvalid = true }
            return false
        }
        switch role {
        case .excluded:
            return false
        case .archived, .unclassified:
            break
        }
        // Bound both verified and unclassified evidence; never silently
        // accept a suffix after exceeding the memory budget.
        guard candidateCount < Self.maximumFrames else {
            boundaryInvalid = true
            return false
        }
        candidateCount += 1
        switch role {
        case .archived:
            archivedTypeCounts[type, default: 0] += 1
            // Exact duplicates cannot substitute for a missing distinct packet.
            let payload = Data(inner)
            identities.insert(SHA256.hash(data: payload))
            if type == BandPacket.historicalData, inner.count == 112, inner[1] == 18 {
                v18Frames.insert(payload)
            }
            return true
        case .unclassified:
            unclassifiedTypeCounts[type, default: 0] += 1
            return false
        case .excluded:
            return false
        }
    }

    mutating func seal() -> Evidence {
        let result = Evidence(hasScopedBurst: hasOpenBurst && !boundaryInvalid,
                              archivedTypeCounts: archivedTypeCounts,
                              unclassifiedTypeCounts: unclassifiedTypeCounts,
                              distinctFrames: identities.count,
                              frameDigests: identities.map { Data($0) }.sorted { $0.lexicographicallyPrecedes($1) },
                              isBareEnd: !hasOpenBurst && !boundaryInvalid && !hasUnscopedPayload && candidateCount == 0,
                              v18Frames: v18Frames)
        self = Self()
        return result
    }
}

/// Validates burst metadata (`HISTORY_END`), tracks token lifecycles (so duplicates
/// are rejected while failed ACKs remain retryable), and enforces NO trim ACK (`0x17`)
/// on unvalidated or incomplete bursts.
struct HistoryTransferIntegrityTracker: Equatable {
    enum TokenLifecycle: Equatable {
        case inFlightPersistence
        case acknowledged
        case ackFailed
        case incompleteNeedsRetry(attempts: Int, deficit: Int)
        case exhaustedUnrecoverable(deficit: Int)
    }

    enum HistoryEndDecision: Equatable {
        case ignoreDuplicateInFlight
        case ignoreAlreadyAcknowledged
        case persistAndAcknowledge(allowHardwareAck: Bool, allowRetryRecovery: Bool)
        case persistOnlyIncomplete(deficit: Int, allowRetryRecovery: Bool)
    }

    struct IncompleteBurstRecord: Equatable {
        let tokenHex: String
        let expected: UInt32
        let observedRaw: Int
        let uniqueValidated: Int
        let unclassifiedTypeCounts: [UInt8: Int]
        let missingDeficit: Int
        let attempts: Int

        var reason: String {
            if !unclassifiedTypeCounts.isEmpty {
                return "Unclassified history-route packets (\(HistoryBurstFrameAccounting.describe(unclassifiedTypeCounts))); \(missingDeficit) unverified expected frame(s); trim ACK withheld"
            }
            return missingDeficit > 0
                ? "Unvalidated burst (missing \(missingDeficit) packet(s)); trim ACK withheld"
                : "Unvalidated burst framing, duplicate packets or corrupt data; trim ACK withheld"
        }
    }

    let maxGapRetries: Int
    private var tokenStates: [[UInt8]: TokenLifecycle] = [:]
    private var reportedIncompleteToken: [UInt8]?
    private(set) var incompleteBursts: [[UInt8]: IncompleteBurstRecord] = [:]

    private(set) var duplicateHistoryEndCount: Int = 0
    private(set) var missingPacketCount: Int = 0
    private(set) var recoveredMissingCount: Int = 0
    private(set) var corruptBurstCount: Int = 0
    private(set) var retryExhaustedBursts: Int = 0
    private(set) var incompleteReason: String?

    // Aligned with BandLink's bounded outer recovery budget (1 initial pass + up to 2
    // intra-session recoveries) to protect battery, thermal, and background task limits.
    // WHOOP 5.83.0 static binary (0x101808214) uses 15 retries; STRAP keeps strict 0-missing ACK gating.
    init(maxGapRetries: Int = 3) {
        self.maxGapRetries = max(0, maxGapRetries)
    }

    mutating func reset() {
        tokenStates.removeAll(keepingCapacity: false)
        incompleteBursts.removeAll(keepingCapacity: false)
        duplicateHistoryEndCount = 0
        missingPacketCount = 0
        recoveredMissingCount = 0
        corruptBurstCount = 0
        retryExhaustedBursts = 0
        incompleteReason = nil
        reportedIncompleteToken = nil
    }

    // Production passes the complete evidence object, so future packet-role
    // changes cannot accidentally omit a validation input at the call site.
    mutating func noteHistoryEnd(
        token: [UInt8],
        declaredExpectedFrames: UInt32,
        transport: HistoryBurstFrameAccounting.Evidence,
        uniqueValidatedRecords: Int,
        burstHadUndecodableV18: Bool = false,
        burstHadCorruptBytes: Bool = false
    ) -> HistoryEndDecision {
        noteHistoryEnd(token: token, declaredExpectedFrames: declaredExpectedFrames,
                       observedRawFrames: transport.total,
                       distinctTransportFrames: transport.distinctFrames,
                       uniqueValidatedRecords: uniqueValidatedRecords,
                       hasScopedBurst: transport.hasScopedBurst,
                       burstHadUndecodableV18: burstHadUndecodableV18,
                       burstHadCorruptBytes: burstHadCorruptBytes,
                       unclassifiedTypeCounts: transport.unclassifiedTypeCounts)
    }

    mutating func noteHistoryEnd(
        token: [UInt8],
        declaredExpectedFrames: UInt32,
        observedRawFrames: Int,
        distinctTransportFrames: Int,
        uniqueValidatedRecords: Int,
        hasScopedBurst: Bool = true,
        burstHadUndecodableV18: Bool = false,
        burstHadCorruptBytes: Bool = false,
        unclassifiedTypeCounts: [UInt8: Int] = [:]
    ) -> HistoryEndDecision {
        if let existing = tokenStates[token] {
            switch existing {
            case .inFlightPersistence:
                duplicateHistoryEndCount += 1
                return .ignoreDuplicateInFlight
            case .acknowledged:
                duplicateHistoryEndCount += 1
                return .ignoreAlreadyAcknowledged
            case .ackFailed:
                break // Legitimate retry after prior failed write/ACK!
            case .incompleteNeedsRetry:
                break // Re-evaluate recovery attempt!
            case .exhaustedUnrecoverable:
                duplicateHistoryEndCount += 1
                return .ignoreDuplicateInFlight
            }
        }

        let expected = Int(clamping: declaredExpectedFrames)
        let previous = incompleteBursts[token]
        // A repeated END without a new START/payload is not a new 0-record
        // transfer. Preserve the earlier deficit and its evidence while
        // keeping the bounded retry policy. Never authorize an ACK from it.
        let markerOnlyRetry = !hasScopedBurst && observedRawFrames == 0 &&
            previous?.expected == declaredExpectedFrames
        let actualDeficit = max(0, expected - max(0, min(observedRawFrames, distinctTransportFrames)))
        let deficit = markerOnlyRetry ? (previous?.missingDeficit ?? actualDeficit) : actualDeficit
        let unresolvedTypes = markerOnlyRetry
            ? (previous?.unclassifiedTypeCounts ?? unclassifiedTypeCounts)
            : unclassifiedTypeCounts
        let burstInvalid = !hasScopedBurst || observedRawFrames != expected ||
            distinctTransportFrames != expected || burstHadUndecodableV18 ||
            burstHadCorruptBytes || !unresolvedTypes.isEmpty

        if burstInvalid {
            if burstHadCorruptBytes || burstHadUndecodableV18 {
                corruptBurstCount += 1
            }
            let priorAttempts: Int
            if case .incompleteNeedsRetry(let prev, _) = tokenStates[token] {
                priorAttempts = prev
            } else {
                priorAttempts = 0
            }
            let nextAttempts = priorAttempts + 1
            let canRetry = nextAttempts <= maxGapRetries
            if canRetry {
                tokenStates[token] = .incompleteNeedsRetry(attempts: nextAttempts, deficit: deficit)
            } else {
                tokenStates[token] = .exhaustedUnrecoverable(deficit: deficit)
                retryExhaustedBursts += 1
            }
            // Replace the token's prior deficit rather than accumulating
            // multiple reports of the same incomplete transfer.
            missingPacketCount = max(0, missingPacketCount - (previous?.missingDeficit ?? 0)) + deficit
            let hex = token.map { String(format: "%02x", $0) }.joined()
            let record = IncompleteBurstRecord(
                tokenHex: hex,
                expected: declaredExpectedFrames,
                observedRaw: markerOnlyRetry ? (previous?.observedRaw ?? observedRawFrames) : observedRawFrames,
                uniqueValidated: markerOnlyRetry ? (previous?.uniqueValidated ?? uniqueValidatedRecords) : uniqueValidatedRecords,
                unclassifiedTypeCounts: unresolvedTypes,
                missingDeficit: deficit,
                attempts: nextAttempts
            )
            incompleteBursts[token] = record
            reportedIncompleteToken = token
            incompleteReason = record.reason
            return .persistOnlyIncomplete(deficit: deficit, allowRetryRecovery: canRetry)
        }

        // Valid burst: if this token previously had missing packets that are now recovered, resolve cleanly.
        if let recovered = incompleteBursts.removeValue(forKey: token) {
            recoveredMissingCount += recovered.missingDeficit
            missingPacketCount = max(0, missingPacketCount - recovered.missingDeficit)
            if reportedIncompleteToken == token {
                let remaining = incompleteBursts.min { $0.value.tokenHex < $1.value.tokenHex }
                reportedIncompleteToken = remaining?.key
                incompleteReason = remaining?.value.reason
                if incompleteReason == nil, corruptBurstCount > 0 {
                    incompleteReason = "Corrupt history burst data recorded during this transfer; trim ACK withheld"
                }
            }
        }

        tokenStates[token] = .inFlightPersistence
        return .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false)
    }

    mutating func markTokenAcknowledged(_ token: [UInt8]) {
        tokenStates[token] = .acknowledged
    }

    mutating func markTokenPersistenceOrAckFailed(_ token: [UInt8], reason: String) {
        tokenStates[token] = .ackFailed
        reportedIncompleteToken = nil
        incompleteReason = reason
    }

    // A zero packet deficit does not establish firmware ACK settlement.
    var hasUnacknowledgedTokens: Bool {
        tokenStates.values.contains { $0 != .acknowledged }
    }

    var unrecoverableMissingCount: Int {
        missingPacketCount + (corruptBurstCount > 0 ? 1 : 0)
    }

    var hasUnrecoverableMissing: Bool {
        !incompleteBursts.isEmpty || missingPacketCount > 0 || corruptBurstCount > 0 || retryExhaustedBursts > 0
    }
}

/// Process-wide samples taken at drain boundaries and at the existing 1 Hz tick.
struct HistoryProcessResources {
    let footprintBytes: UInt64
    let cpuSeconds: TimeInterval

    static func read() -> Self? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { buffer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), buffer, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return Self(footprintBytes: info.phys_footprint, cpuSeconds: user + system)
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
    var acknowledgedRecords: Int = 0
    var missingPacketCount: Int = 0
    var recoveredPacketCount: Int = 0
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
    var backgroundSyncAdoptedActiveDrain: Int = 0
    var sqliteTransactionDurationSeconds: TimeInterval = 0
    var databaseBytes: Int64 = 0
    var walBytes: Int64 = 0
    var peakHistoryBufferRecords: Int = 0
    var peakSampledProcessBytes: UInt64 = 0
    var historyProcessCPUSeconds: TimeInterval?
    var firstHistoryRecordLatencySeconds: TimeInterval?
    var historyAckLatencySeconds: TimeInterval?

    var summaryLogLine: String {
        let cold = coldStartConnectLatencySeconds.map { String(format: "%.2fs", $0) } ?? "nil"
        let auth = authenticatedReadinessLatencySeconds.map { String(format: "%.2fs", $0) } ?? "nil"
        let rateBps = String(format: "%.0fB/s", historyThroughputBytesPerSecond)
        let rateRps = String(format: "%.1frec/s", historyThroughputRecordsPerSecond)
        let dbKB = databaseBytes / 1024
        let walKB = walBytes / 1024
        let sqliteMS = String(format: "%.1f", sqliteTransactionDurationSeconds * 1000)
        let cpu = historyProcessCPUSeconds.map { String(format: "%.2fs", $0) } ?? "nil"
        let first = firstHistoryRecordLatencySeconds.map { String(format: "%.2fs", $0) } ?? "nil"
        let ack = historyAckLatencySeconds.map { String(format: "%.3fs", $0) } ?? "nil"
        return "perf cold=\(cold) ready=\(auth) recv=\(receivedRecords) durable=\(durableRecords) acked=\(acknowledgedRecords) miss=\(missingPacketCount) recov=\(recoveredPacketCount) gaps=\(sequenceGapCount) dup=\(duplicatePacketCount) upgraded=\(richerRetransmissionCount) peakBuf=\(peakHistoryBufferRecords) peakSampledKB=\(peakSampledProcessBytes / 1024) cpu=\(cpu) first=\(first) ack=\(ack) sqliteMs=\(sqliteMS) db=\(dbKB)KB/\(walKB)KB rate=\(rateBps)/\(rateRps) btRecov=\(btInterruptionRecoveryCount) restore=\(restorationResumeCount) bg=\(backgroundSyncSuccesses)/\(backgroundSyncAttempts) exp=\(backgroundSyncExpirations)"
    }
}

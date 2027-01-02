import Foundation

/// Immutable original notification. A bounded analysis window must not impose
/// a retention limit on durable beat history. Legacy records keep unknown
/// subsecond receipt time nil instead of inventing precision.
struct LiveRRRecord: Codable, Equatable, Identifiable {
    let id: String
    let source: String
    let receivedAtUnix: Double?
    let sample: LiveSample
    // Only set at receipt for a bonded device confirmed worn, not charging or in workout mode.
    // Older records decode with nil and cannot attest to live-only stress eligibility.
    var stressEligibleDeviceToken: String? = nil
    var provenance: PacketProvenance? = nil

    struct PacketProvenance: Codable, Equatable {
        let strapUnix: UInt32?
        let strapSubsecQ15: UInt16?
        let packetRevision: UInt8?
        let captureNotificationTime: Double?
        let deviceID: String?
        let connectionGeneration: UInt64?
        let clockSynchronized: Bool
        let clockOffsetSeconds: Double?
        let measurementUnix: Double?
        let staleBufferedAtReceipt: Bool
        let clockRejectionReason: String?
        let rrDeclaredCount: Int?
        let rrInvalidSlotMask: Int?
        let packetIdentityKey: String

        init(
            strapUnix: UInt32? = nil,
            strapSubsecQ15: UInt16? = nil,
            packetRevision: UInt8? = nil,
            captureNotificationTime: Double? = nil,
            deviceID: String? = nil,
            connectionGeneration: UInt64? = nil,
            clockSynchronized: Bool = false,
            clockOffsetSeconds: Double? = nil,
            measurementUnix: Double? = nil,
            staleBufferedAtReceipt: Bool = false,
            clockRejectionReason: String? = nil,
            rrDeclaredCount: Int? = nil,
            rrInvalidSlotMask: Int? = nil,
            packetIdentityKey: String = ""
        ) {
            self.strapUnix = strapUnix
            self.strapSubsecQ15 = strapSubsecQ15
            self.packetRevision = packetRevision
            self.captureNotificationTime = captureNotificationTime
            self.deviceID = deviceID
            self.connectionGeneration = connectionGeneration
            self.clockSynchronized = clockSynchronized
            self.clockOffsetSeconds = clockOffsetSeconds
            self.measurementUnix = measurementUnix
            self.staleBufferedAtReceipt = staleBufferedAtReceipt
            self.clockRejectionReason = clockRejectionReason
            self.rrDeclaredCount = rrDeclaredCount
            self.rrInvalidSlotMask = rrInvalidSlotMask
            self.packetIdentityKey = packetIdentityKey
        }
    }

    init(
        id: String,
        source: String,
        receivedAtUnix: Double?,
        sample: LiveSample,
        stressEligibleDeviceToken: String? = nil,
        provenance: PacketProvenance? = nil
    ) {
        self.id = id
        self.source = source
        self.receivedAtUnix = receivedAtUnix
        self.sample = sample
        self.stressEligibleDeviceToken = stressEligibleDeviceToken
        self.provenance = provenance
    }

    static func stressDeviceToken(_ deviceID: String?) -> String? {
        guard let value = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return PersistenceDiagnostics.digest(Data(("strap.stress.live.device:" + value).utf8))
    }

    static func packetIdentityKey(
        source: String,
        deviceID: String?,
        connectionGeneration: UInt64?,
        strapUnix: UInt32?,
        strapSubsecQ15: UInt16?,
        receivedAtUnix: Double?,
        sample: LiveSample
    ) -> String {
        let dev = deviceID ?? "-"
        let gen = connectionGeneration.map(String.init) ?? "-"
        if let strapUnix {
            let sub = strapSubsecQ15.map(String.init) ?? "-"
            return "\(source)|\(dev)|g\(gen)|band:\(strapUnix).\(sub)"
        }
        let rx = receivedAtUnix.map { String(format: "%.6f", $0) } ?? "nil"
        return "\(source)|\(dev)|g\(gen)|rx:\(rx)|s:\(sample.unix)"
    }

    static func received(_ sample: LiveSample, source: String, at date: Date = Date(),
                         stressEligibleDeviceToken: String? = nil,
                         provenance: PacketProvenance? = nil) -> LiveRRRecord {
        LiveRRRecord(id: UUID().uuidString, source: source, receivedAtUnix: date.timeIntervalSince1970,
                     sample: sample, stressEligibleDeviceToken: stressEligibleDeviceToken,
                     provenance: provenance)
    }
    static func legacy(_ sample: LiveSample) throws -> LiveRRRecord {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let digest = PersistenceDiagnostics.digest(try encoder.encode(sample))
        return LiveRRRecord(id: "legacy:" + digest, source: "retained-live-RR-preferences",
                            receivedAtUnix: nil, sample: sample)
    }
}


/// Connection-local, source-separated input evidence for a future live
/// stress consumer. Receipt seconds are not band beat identities. Do not
/// merge sources, restore old buffers, or infer motion/awake state.
struct LiveRRSourceWindows: Equatable {
    struct Coverage: Equatable {
        let source: String
        let observedSeconds: Int
        let validBeats: Int
        let beatDurationSeconds: Double
        let latestUnix: Int
        let spanSeconds: Int
        let longestContiguousSeconds: Int
    }

    static let horizonSeconds = 300
    private var bySource: [String: [Int: LiveSample]] = [:]

    mutating func ingest(_ row: LiveRRRecord) {
        // Only the known live transports; legacy/import is not live.
        // A new receipt must not promote old buffered evidence as fresh.
        guard row.source == "WHOOP Type-40" || row.source == "Bluetooth 2A37",
              row.receivedAtUnix != nil,
              row.provenance?.staleBufferedAtReceipt != true,
              !row.sample.rrIntervalsMS.isEmpty else { return }
        let sample = row.sample
        var rows = bySource[row.source, default: [:]]
        if let newest = rows.keys.max(), sample.unix < newest - Self.horizonSeconds + 1 { return }
        if let previous = rows[sample.unix],
           !Hrv.preferRetransmittedRR(
               sample.rrWithInvalidBoundaries,
               over: previous.rrWithInvalidBoundaries
           ) { return }
        rows[sample.unix] = sample
        let newest = max(sample.unix, rows.keys.max() ?? sample.unix)
        rows = rows.filter { $0.key >= newest - Self.horizonSeconds + 1 }
        bySource[row.source] = rows
    }

    /// Receipt-time samples stay source-separated and bounded to the live horizon.
    func samplesBySource(at nowUnix: Int) -> [String: [LiveSample]] {
        bySource.mapValues { rows in
            rows.values.filter {
                $0.unix <= nowUnix && $0.unix >= nowUnix - Self.horizonSeconds + 1
            }.sorted { $0.unix < $1.unix }
        }
    }

    func coverage(at nowUnix: Int) -> [Coverage] {
        bySource.keys.sorted().compactMap { source in
            guard let rows = bySource[source] else { return nil }
            let ordered = rows.values.filter {
                $0.unix <= nowUnix && $0.unix >= nowUnix - Self.horizonSeconds + 1 &&
                $0.rrIntervalsMS.contains { (300...2000).contains($0) }
            }.sorted { $0.unix < $1.unix }
            guard let first = ordered.first, let last = ordered.last else { return nil }
            var longest = 0
            var current = 0
            var previous: Int?
            var beats = 0
            var duration = 0.0
            for sample in ordered {
                current = previous.map { sample.unix == $0 + 1 } == true ? current + 1 : 1
                longest = max(longest, current)
                previous = sample.unix
                for rr in sample.rrIntervalsMS where (300...2000).contains(rr) {
                    beats += 1
                    duration += Double(rr) / 1000
                }
            }
            return Coverage(source: source, observedSeconds: ordered.count, validBeats: beats,
                            beatDurationSeconds: duration, latestUnix: last.unix,
                            spanSeconds: last.unix - first.unix + 1, longestContiguousSeconds: longest)
        }
    }
}

/// Shadow-only measurement-time window preserving packet identity, dual clocks,
/// subsecond band resolution, source separation, generation/device boundaries, and
/// idempotent duplicate handling without altering protected production scoring.
struct LiveMeasurementShadowWindow: Equatable {
    struct Stats: Equatable {
        var acceptedPackets = 0
        var sameReceiptSecondDistinctCount = 0
        var exactDuplicatesIgnored = 0
        var conflictingDuplicatesReplaced = 0
        var outOfOrderAcceptedCount = 0
        var staleBufferedRejected = 0
        var invalidClockRejected = 0
        var futureClockRejected = 0
        var clockResetFences = 0
        var deviceOrGenerationRejected = 0
        var crossTransportPacketsBySource: [String: Int] = [:]
    }

    struct PacketEntry: Equatable {
        let packetKey: String
        let measurementSecond: Int
        let measurementUnix: Double
        let subsecQ15: UInt16
        let receivedAtUnix: Double
        let sample: LiveSample
    }

    enum IngestOutcome: String, Equatable {
        case accepted
        case updatedPreferredRetransmission
        case ignoredDuplicate
        case rejectedInvalidSource
        case rejectedMissingReceipt
        case rejectedEmptyRR
        case rejectedDeviceOrGenerationMismatch
        case rejectedInvalidOrUnsyncedClock
        case rejectedFutureTimestamp
        case rejectedStaleBuffered
        case rejectedClockResetOrWrap
    }

    static let horizonSeconds = LiveRRSourceWindows.horizonSeconds

    private(set) var boundDeviceToken: String?
    private(set) var activeGeneration: UInt64?
    private(set) var clockEpoch = 0
    private(set) var stats = Stats()
    private var bySourcePackets: [String: [String: PacketEntry]] = [:]
    private var highestMeasurementBySource: [String: Double] = [:]
    private struct ReceiptBucket: Equatable {
        let second: Int
        let keys: Set<String>
    }
    private var receiptBucketKeysBySource: [String: ReceiptBucket] = [:]

    mutating func resetForReconnectOrDeviceSwitch(deviceToken: String?, generation: UInt64?) {
        boundDeviceToken = deviceToken
        activeGeneration = generation
        clockEpoch += 1
        bySourcePackets.removeAll()
        highestMeasurementBySource.removeAll()
        receiptBucketKeysBySource.removeAll()
    }

    @discardableResult
    mutating func ingest(
        _ row: LiveRRRecord,
        requiredDeviceToken: String? = nil,
        currentGeneration: UInt64? = nil
    ) -> IngestOutcome {
        guard row.source == "WHOOP Type-40" || row.source == "Bluetooth 2A37" else {
            return .rejectedInvalidSource
        }
        guard let receivedAt = row.receivedAtUnix, receivedAt.isFinite else {
            return .rejectedMissingReceipt
        }
        guard !row.sample.rrIntervalsMS.isEmpty else {
            return .rejectedEmptyRR
        }
        if let requiredDeviceToken {
            guard row.stressEligibleDeviceToken == requiredDeviceToken else {
                stats.deviceOrGenerationRejected += 1
                return .rejectedDeviceOrGenerationMismatch
            }
            if let existing = boundDeviceToken, existing != requiredDeviceToken {
                resetForReconnectOrDeviceSwitch(deviceToken: requiredDeviceToken, generation: currentGeneration)
            } else {
                boundDeviceToken = requiredDeviceToken
            }
        }
        if let expectedGen = currentGeneration {
            if let active = activeGeneration, active != expectedGen {
                resetForReconnectOrDeviceSwitch(deviceToken: boundDeviceToken, generation: expectedGen)
            } else {
                activeGeneration = expectedGen
            }
            if let pktGen = row.provenance?.connectionGeneration, pktGen != expectedGen {
                stats.deviceOrGenerationRejected += 1
                return .rejectedDeviceOrGenerationMismatch
            }
        }

        let measurementUnix: Double
        let subsecQ15: UInt16
        if row.source == "WHOOP Type-40" {
            guard let prov = row.provenance else {
                stats.invalidClockRejected += 1
                return .rejectedInvalidOrUnsyncedClock
            }
            switch prov.clockRejectionReason {
            case "clock_reset_or_wrap":
                clockEpoch += 1
                bySourcePackets.removeAll()
                highestMeasurementBySource.removeAll()
                receiptBucketKeysBySource.removeAll()
                stats.clockResetFences += 1
                return .rejectedClockResetOrWrap
            case "future_strap_timestamp":
                stats.futureClockRejected += 1
                return .rejectedFutureTimestamp
            case "stale_buffered_timestamp":
                stats.staleBufferedRejected += 1
                return .rejectedStaleBuffered
            case .some:
                stats.invalidClockRejected += 1
                return .rejectedInvalidOrUnsyncedClock
            case nil:
                if prov.staleBufferedAtReceipt {
                    stats.staleBufferedRejected += 1
                    return .rejectedStaleBuffered
                }
                // PacketProvenance stores the synchronization flag, not ClockResolution.clockVerified.
                // The rejection, stale-buffer and resolved measurement checks remain mandatory.
                guard prov.clockSynchronized, let mUnix = prov.measurementUnix, mUnix.isFinite else {
                    stats.invalidClockRejected += 1
                    return .rejectedInvalidOrUnsyncedClock
                }
                measurementUnix = mUnix
                subsecQ15 = prov.strapSubsecQ15 ?? 0
            }
        } else {
            if row.provenance?.staleBufferedAtReceipt == true {
                stats.staleBufferedRejected += 1
                return .rejectedStaleBuffered
            }
            measurementUnix = row.provenance?.measurementUnix ?? receivedAt
            let frac = max(0.0, min(0.99999, measurementUnix - floor(measurementUnix)))
            subsecQ15 = row.provenance?.strapSubsecQ15
                ?? UInt16(min(32767, Int((frac * 32768.0).rounded())))
        }

        let measSecond = Int(floor(measurementUnix))
        let packetKey = "e\(clockEpoch)|\(measSecond)|\(subsecQ15)"
        var sourcePackets = bySourcePackets[row.source, default: [:]]
        let newestSec = max(measSecond, sourcePackets.values.map(\.measurementSecond).max() ?? measSecond)
        if measSecond < newestSec - Self.horizonSeconds + 1 {
            stats.staleBufferedRejected += 1
            return .rejectedStaleBuffered
        }

        if let high = highestMeasurementBySource[row.source], measurementUnix < high {
            if sourcePackets[packetKey] == nil {
                stats.outOfOrderAcceptedCount += 1
            }
        }

        if let existing = sourcePackets[packetKey] {
            if existing.sample.rrWithInvalidBoundaries == row.sample.rrWithInvalidBoundaries {
                stats.exactDuplicatesIgnored += 1
                return .ignoredDuplicate
            }
            if Hrv.preferRetransmittedRR(
                row.sample.rrWithInvalidBoundaries,
                over: existing.sample.rrWithInvalidBoundaries
            ) {
                sourcePackets[packetKey] = PacketEntry(
                    packetKey: packetKey,
                    measurementSecond: measSecond,
                    measurementUnix: measurementUnix,
                    subsecQ15: subsecQ15,
                    receivedAtUnix: receivedAt,
                    sample: row.sample
                )
                bySourcePackets[row.source] = sourcePackets
                stats.conflictingDuplicatesReplaced += 1
                return .updatedPreferredRetransmission
            }
            stats.exactDuplicatesIgnored += 1
            return .ignoredDuplicate
        }

        sourcePackets[packetKey] = PacketEntry(
            packetKey: packetKey,
            measurementSecond: measSecond,
            measurementUnix: measurementUnix,
            subsecQ15: subsecQ15,
            receivedAtUnix: receivedAt,
            sample: row.sample
        )
        sourcePackets = sourcePackets.filter { $0.value.measurementSecond >= newestSec - Self.horizonSeconds + 1 }
        bySourcePackets[row.source] = sourcePackets
        highestMeasurementBySource[row.source] = max(highestMeasurementBySource[row.source] ?? measurementUnix, measurementUnix)

        let rxSecond = Int(floor(receivedAt))
        if let prevBucket = receiptBucketKeysBySource[row.source], prevBucket.second == rxSecond {
            var keys = prevBucket.keys
            let inserted = keys.insert(packetKey).inserted
            receiptBucketKeysBySource[row.source] = ReceiptBucket(second: rxSecond, keys: keys)
            if inserted && keys.count > 1 {
                stats.sameReceiptSecondDistinctCount += 1
            }
        } else {
            receiptBucketKeysBySource[row.source] = ReceiptBucket(second: rxSecond, keys: [packetKey])
        }

        stats.acceptedPackets += 1
        stats.crossTransportPacketsBySource[row.source, default: 0] += 1
        return .accepted
    }

    func entriesBySource(at nowUnix: Int) -> [String: [PacketEntry]] {
        bySourcePackets.mapValues { packets in
            packets.values.filter {
                $0.measurementSecond <= nowUnix && $0.measurementSecond >= nowUnix - Self.horizonSeconds + 1
            }.sorted {
                if $0.measurementSecond != $1.measurementSecond {
                    return $0.measurementSecond < $1.measurementSecond
                }
                if $0.subsecQ15 != $1.subsecQ15 {
                    return $0.subsecQ15 < $1.subsecQ15
                }
                return $0.receivedAtUnix < $1.receivedAtUnix
            }
        }
    }

    func asLiveRRSourceWindows(at nowUnix: Int) -> LiveRRSourceWindows {
        var windows = LiveRRSourceWindows()
        for source in bySourcePackets.keys.sorted() {
            let entries = entriesBySource(at: nowUnix)[source] ?? []
            var grouped: [Int: [PacketEntry]] = [:]
            for entry in entries {
                grouped[entry.measurementSecond, default: []].append(entry)
            }
            for sec in grouped.keys.sorted() {
                guard let group = grouped[sec], let first = group.first else { continue }
                let combinedClean = group.flatMap { $0.sample.rrIntervalsMS }
                let combinedBoundaries = group.flatMap { $0.sample.rrWithInvalidBoundaries }
                let hasDisc = combinedBoundaries.contains(0)
                var mask = 0
                if hasDisc && combinedBoundaries.count < Int.bitWidth - 1 {
                    for (idx, val) in combinedBoundaries.enumerated() where val == 0 {
                        mask |= (1 << idx)
                    }
                }
                let hr = group.last?.sample.heartRate ?? first.sample.heartRate
                let sample = LiveSample(
                    unix: sec,
                    heartRate: hr,
                    rrIntervalsMS: combinedClean,
                    rrDeclaredCount: hasDisc ? combinedBoundaries.count : nil,
                    rrInvalidSlotMask: hasDisc ? mask : nil
                )
                windows.ingest(LiveRRRecord(
                    id: "shadow:\(source):\(sec)",
                    source: source,
                    receivedAtUnix: Double(sec),
                    sample: sample
                ))
            }
        }
        return windows
    }

    func coverage(at nowUnix: Int) -> [LiveRRSourceWindows.Coverage] {
        asLiveRRSourceWindows(at: nowUnix).coverage(at: nowUnix)
    }
}

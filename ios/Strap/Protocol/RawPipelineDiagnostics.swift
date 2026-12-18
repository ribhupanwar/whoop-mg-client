import Foundation

/// Verified WHOOP 5/MG raw-IMU command sequence and bounded session policy.
///
/// Hardware validation establishes that TOGGLE_IMU_MODE (0x6A) [0x01, 0x01] on its own
/// returns SUCCESS without starting the producer; START_RAW_DATA (0x51) [0x01] must precede it.
enum RawIMUCommandSequence {
    struct CommandSpec: Equatable {
        let opcode: UInt8
        let body: [UInt8]
    }

    static let startIMU: [CommandSpec] = [
        CommandSpec(opcode: BandCommand.startRawData.rawValue, body: [0x01]),
        CommandSpec(opcode: BandCommand.setIMUStream.rawValue, body: [0x01, 0x01]),
    ]

    static let stopIMU: [CommandSpec] = [
        CommandSpec(opcode: BandCommand.stopRawData.rawValue, body: [0x01]),
        CommandSpec(opcode: BandCommand.setIMUStream.rawValue, body: [0x01, 0x00]),
    ]

    static let minimumDurationSeconds: TimeInterval = 15
    static let defaultDurationSeconds: TimeInterval = 60
    static let maximumDurationSeconds: TimeInterval = 300

    static func clampDuration(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return defaultDurationSeconds }
        return min(maximumDurationSeconds, max(minimumDurationSeconds, seconds))
    }
}

/// Bounded, passive byte evidence. Full raw capture remains the source of
/// truth: this is a sampled runtime summary, not a census or a new decoder.
/// Never add a database write or waveform copy to the BLE frame callback.
struct RawByteEvidence: Equatable, Codable {
    static let maxLayouts = 64
    static let maxTrackedOffsets = 16_384
    static let maximumFullLayoutLength = 4096
    static let initialSamples = 16
    static let sampleStride = 64

    struct OffsetEvidence: Equatable, Codable {
        var minimum = 255
        var maximum = 0
        var nonzero = 0
        // Four bit masks represent the exact observed set of UInt8 values.
        var seen0: UInt64 = 0
        var seen1: UInt64 = 0
        var seen2: UInt64 = 0
        var seen3: UInt64 = 0

        var distinctValues: Int {
            seen0.nonzeroBitCount + seen1.nonzeroBitCount +
            seen2.nonzeroBitCount + seen3.nonzeroBitCount
        }

        mutating func observe(_ byte: UInt8) {
            let value = Int(byte)
            minimum = min(minimum, value)
            maximum = max(maximum, value)
            if value != 0 { nonzero += 1 }
            let bit: UInt64 = 1 << (value & 63)
            switch value >> 6 {
            case 0: seen0 |= bit
            case 1: seen1 |= bit
            case 2: seen2 |= bit
            default: seen3 |= bit
            }
        }
    }

    /// Sampled, non-causal comparisons of exact R18 raw fields.
    /// These are diagnostics only: no quality threshold or physiological unit is inferred.
    struct V18RelationshipEvidence: Equatable, Codable {
        struct Group: Equatable, Codable {
            var frames = 0
            var framesWithValidDeclaredRR = 0
            var framesWithAnyPSNRUnavailable = 0
            var framesWithBothPSNRUnavailable = 0
            var framesWithInBandOxygenCandidate = 0

            mutating func observe(validRR: Bool, unavailableA: Bool, unavailableB: Bool,
                                  inBandOxygen: Bool) {
                frames += 1
                if validRR { framesWithValidDeclaredRR += 1 }
                if unavailableA || unavailableB { framesWithAnyPSNRUnavailable += 1 }
                if unavailableA && unavailableB { framesWithBothPSNRUnavailable += 1 }
                if inBandOxygen { framesWithInBandOxygenCandidate += 1 }
            }
        }

        /// Additional corpus-corroborated bit/byte relationships. Counters
        /// keep their own denominator because older exports lack this section.
        /// Never reject a packet or gate physiological scoring on these observations.
        struct AdditionalRelationships: Equatable, Codable {
            var frames = 0
            var bit25And73Bit0Matches = 0
            var bit25Bit3Set = 0
            var bit25Bit3Without73Bit3 = 0
            var baselineBothZero = 0
            var baselineMixedZero = 0
            var amplitudeBoth128 = 0
            var amplitudeMixed128 = 0
            var stepOverrideInactive = 0
            var stepOverrideInactiveWithAlternate = 0
            var stepOverrideActive = 0
            var stepOverrideUnknown = 0
            var sourceSelectionAndHold = 0
            var sourceSelectionWithoutHold = 0
            var holdWithoutSourceSelection = 0

            mutating func observe(_ inner: [UInt8]) {
                frames += 1
                if (inner[25] & 1) == (inner[73] & 1) {
                    bit25And73Bit0Matches += 1
                }
                if inner[25] & 8 != 0 {
                    bit25Bit3Set += 1
                    if inner[73] & 8 == 0 { bit25Bit3Without73Bit3 += 1 }
                }
                let baselineBZero = inner[98] == 0
                let baselineAZero = inner[99] == 0
                if baselineAZero && baselineBZero { baselineBothZero += 1 }
                if baselineAZero != baselineBZero { baselineMixedZero += 1 }
                let ampB128 = inner[100] == 128
                let ampA128 = inner[101] == 128
                if ampA128 && ampB128 { amplitudeBoth128 += 1 }
                if ampA128 != ampB128 { amplitudeMixed128 += 1 }
                switch inner[56] {
                case 0:
                    stepOverrideInactive += 1
                    if inner[53] != 0 || inner[54] != 0 {
                        stepOverrideInactiveWithAlternate += 1
                    }
                case 0x10: stepOverrideActive += 1
                default: stepOverrideUnknown += 1
                }
                let selected = inner[28] & 0x10 != 0
                let hold = inner[28] & 0x20 != 0
                if selected && hold { sourceSelectionAndHold += 1 }
                if selected && !hold { sourceSelectionWithoutHold += 1 }
                if !selected && hold { holdWithoutSourceSelection += 1 }
            }
        }

        // Optional to decode exports from before this evidence was added.
        var additional: AdditionalRelationships? = nil
        var frames = 0
        var bit24And28Bit6Matches = 0
        var bit27And73StateGroupMatches = 0
        var byte32Equals255 = Group()
        var byte32Other = Group()
        var byte97EqualsZero = Group()
        var byte97Nonzero = Group()

        mutating func observe(_ inner: [UInt8]) {
            guard inner.count == 112, inner[0] == 0x2F, inner[1] == 18 else { return }
            frames += 1
            if additional == nil { additional = AdditionalRelationships() }
            additional?.observe(inner)
            if (inner[24] & 0x40) == (inner[28] & 0x40) { bit24And28Bit6Matches += 1 }
            if ((inner[27] >> 5) & 3) == ((inner[73] >> 4) & 3) {
                bit27And73StateGroupMatches += 1
            }

            // Inspect only declared RR slots (inner 16...23, NOT inner 24...31).
            // Count the presence of any usable declared beat, not a quality score.
            let count = Int(inner[15])
            var validRR = false
            if (1...4).contains(count) {
                for index in 0..<count {
                    let offset = 16 + index * 2
                    let raw = UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8)
                    if (200...3000).contains(Int(Int16(bitPattern: raw))) {
                        validRR = true
                        break
                    }
                }
            }
            let unavailableA = inner[101] == 0x80
            let unavailableB = inner[100] == 0x80
            let inBandOxygen = (70...100).contains(Int(inner[74]))
            if inner[32] == 255 {
                byte32Equals255.observe(validRR: validRR, unavailableA: unavailableA,
                    unavailableB: unavailableB, inBandOxygen: inBandOxygen)
            } else {
                byte32Other.observe(validRR: validRR, unavailableA: unavailableA,
                    unavailableB: unavailableB, inBandOxygen: inBandOxygen)
            }
            if inner[97] == 0 {
                byte97EqualsZero.observe(validRR: validRR, unavailableA: unavailableA,
                    unavailableB: unavailableB, inBandOxygen: inBandOxygen)
            } else {
                byte97Nonzero.observe(validRR: validRR, unavailableA: unavailableA,
                    unavailableB: unavailableB, inBandOxygen: inBandOxygen)
            }
        }
    }

    struct Layout: Equatable, Codable {
        let offsets: [Int]
        var observations: [OffsetEvidence]
        var framesSeen = 0
        var framesSampled = 0
        // Optional so older exported layouts decode without these counters.
        var v18Relationships: V18RelationshipEvidence? = nil
        // Optional for old exports. Reference writer, not connected firmware identity.
        var v18FirmwareReference: V18FirmwareReferenceEvidence? = nil

        init(offsets: [Int]) {
            self.offsets = offsets
            observations = Array(repeating: OffsetEvidence(), count: offsets.count)
        }

        mutating func observe(_ inner: [UInt8]) {
            framesSeen += 1
            guard !offsets.isEmpty,
                  framesSeen <= RawByteEvidence.initialSamples ||
                  framesSeen % RawByteEvidence.sampleStride == 0 else { return }
            framesSampled += 1
            for index in offsets.indices {
                observations[index].observe(inner[offsets[index]])
            }
            // Follow the existing sample cadence and layout budget. No raw copying,
            // extra storage transaction, or cross-device/characteristic aggregation.
            if inner.count == 112, inner[0] == 0x2F, inner[1] == 18 {
                if v18Relationships == nil { v18Relationships = V18RelationshipEvidence() }
                v18Relationships?.observe(inner)
                if v18FirmwareReference == nil { v18FirmwareReference = V18FirmwareReferenceEvidence() }
                v18FirmwareReference?.observe(inner)
            }
        }
    }

    private(set) var layouts: [String: Layout] = [:]
    private(set) var additionalLayoutFrames = 0

    static func offsets(for inner: [UInt8]) -> [Int] {
        guard let type = inner.first else { return [] }
        // Do not export raw control-plane or console byte distributions: they
        // may contain device identifiers. Count every shape regardless.
        guard [UInt8(0x28), 0x2B, 0x2F, 0x33, 0x34].contains(type) else { return [] }
        let length = inner.count
        if length <= maximumFullLayoutLength { return Array(0..<length) }
        // Very large dedicated streams are still tracked as a layout. Exact
        // per-position accounting is available in local archive replay.
        return Array(0..<32) + Array((length - 16)..<length)
    }

    mutating func record(characteristic: String, inner: [UInt8]) {
        guard let type = inner.first else { return }
        // Only data families with a documented selector get a secondary-byte
        // group. Do not split control/console by changing sequence numbers.
        let hasSelector = type == 0x28 || type == 0x2B || type == 0x2F
        let selector = hasSelector && inner.count >= 2 ? String(inner[1]) : "-"
        // R22 has multiple emitted layouts of the same length. Preserve the
        // actual raw version/subversion, never the requested configuration.
        // Only the documented historical wrapper establishes these offsets.
        let baseKey = "\(characteristic)|\(type)|\(selector)|\(inner.count)"
        let key: String
        if type == 0x2F, inner.count == 176, inner[1] == 22 {
            key = baseKey + "|variant=\(inner[13]).\(inner[14])"
        } else {
            key = baseKey
        }
        if layouts[key] == nil {
            guard layouts.count < Self.maxLayouts else {
                additionalLayoutFrames += 1
                return
            }
            let offsets = Self.offsets(for: inner)
            let used = layouts.values.reduce(0) { $0 + $1.offsets.count }
            // Count-only layout when the global memory bound is reached.
            // Empty offsets explicitly mean no byte observations, not zeros.
            let available = offsets.count <= max(0, Self.maxTrackedOffsets - used)
                ? offsets : []
            layouts[key] = Layout(offsets: available)
        }
        layouts[key]?.observe(inner)
/// Opt-in foreground sampling. This budget is an engineering guard, not
/// a claim that the firmware supports continuous recording or calibrated vitals.
enum AutomaticRawCollectionPolicy {
    static let duration: TimeInterval = 15
    static let minimumInterval: TimeInterval = 6 * 60 * 60
    static let minimumBatteryPercent = 30
    static let maximumBatteryAge: TimeInterval = 30 * 60

    static func allows(now: Date, lastAttempt: Date?, eligible: Bool,
                       batteryPercent: Int?, batteryObservedAt: Date?) -> Bool {
        guard eligible, let batteryPercent,
              (minimumBatteryPercent...100).contains(batteryPercent),
              let batteryObservedAt else { return false }
        let age = now.timeIntervalSince(batteryObservedAt)
        guard age >= 0, age <= maximumBatteryAge else { return false }
        return lastAttempt.map { now.timeIntervalSince($0) >= minimumInterval } ?? true    }
}

/// Passive per-layer telemetry diagnostics tracking BLE notification -> reassembly/CRC ->
/// parsed inner -> raw JSONL write -> decoder outcome without storing identifiers or secrets.
struct RawPipelineDiagnostics: Equatable, Codable {
    enum MissingFrameStage: String, Equatable, Codable {
        case observed = "observed"
        case notTransmittedAfterAck = "not_transmitted_after_ack"
        case notTransmitted = "not_transmitted"
        case transportReassemblyOrCRCDrop = "transport_reassembly_or_crc_drop"
        case filteredOutsideDrain = "filtered_outside_drain"
        case rawJSONLInactiveOrWriteSkipped = "raw_jsonl_inactive_or_write_skipped"
        case decoderUnsupportedOrMalformed = "decoder_unsupported_or_malformed"
    }

    struct InnerGroupKey: Hashable, Codable {
        let characteristic: String
        let packetType: String
        let historicalVersion: Int?
        let payloadLength: Int

        var rendered: String {
            let ver = historicalVersion.map { "v\($0)" } ?? "-"
            return "\(characteristic)|\(packetType)|\(ver)|len=\(payloadLength)"
        }
    }

    private(set) var sessionTag: String
    private(set) var firmwareRevision: String?
    private(set) var hardwareRevision: String?
    private(set) var modelNumber: String?

    private(set) var notificationChunksByCharacteristic: [String: Int] = [:]
    private(set) var notificationBytesByCharacteristic: [String: Int] = [:]
    private(set) var reassemblyDroppedBytesByCharacteristic: [String: Int] = [:]
    private(set) var reassemblyBadFramesByCharacteristic: [String: Int] = [:]
    private(set) var reassembledFramesByCharacteristic: [String: Int] = [:]

    private(set) var parsedInnerCounts: [String: Int] = [:]
    private(set) var parsedPacketTypeCounts: [String: Int] = [:]
    private(set) var parsedHistoricalVersionCounts: [Int: Int] = [:]
    private(set) var parsedPayloadLengthCounts: [Int: Int] = [:]

    // Optional for backward compatibility with existing exported diagnostics.
    private(set) var byteEvidence: RawByteEvidence? = nil
    // Separate bounded target ledger. Nil in older exported diagnostics
    // means the observation schema was not available, not zero receipts.
    private(set) var targetedWireCoverage: TargetedSensorWireCoverage? = nil
    // Dedicated IMU count-layout hypotheses and phone receipt provenance.
    // Missing in older exports; neither hypothesis proves sensor timing.
    private(set) var dedicatedIMUWireEvidence: DedicatedIMUWireEvidence? = nil
    // Exact R21 reference-writer comparison; nil in earlier exports.
    private(set) var v21ReferenceWriterEvidence: V21ReferenceWriterEvidence? = nil

    private(set) var jsonlWrittenChunks = 0
    private(set) var jsonlWrittenFrames = 0
    private(set) var jsonlSkippedFrames = 0

    // Admission counters are not disk durability or decoder-success counters.
    // Optional for compatibility with older exported diagnostics.
    struct PassiveWireCoverage: Equatable, Codable {
        var admittedChunks = 0
        var admittedBytes = 0
        var rejectedChunks = 0
        var rejectedBytes = 0
        var rejectedByReason: [String: Int] = [:]
        var flushFailures = 0
    }

    private(set) var passiveWireCoverage: PassiveWireCoverage? = nil

    mutating func recordPassiveWireAdmission(byteCount: Int, admitted: Bool, reason: String) {
        var coverage = passiveWireCoverage ?? PassiveWireCoverage()
        if admitted {
            coverage.admittedChunks += 1
            coverage.admittedBytes += max(0, byteCount)
        } else {
            coverage.rejectedChunks += 1
            coverage.rejectedBytes += max(0, byteCount)
            coverage.rejectedByReason[reason, default: 0] += 1
        }
        passiveWireCoverage = coverage
    }

    mutating func recordPassiveWireFlushFailure() {
        var coverage = passiveWireCoverage ?? PassiveWireCoverage()
        coverage.flushFailures += 1
        passiveWireCoverage = coverage
    }

    private(set) var decodedByRoute: [String: Int] = [:]
    private(set) var rejectedByRoute: [String: Int] = [:]

    // Connection-local observations only; optional preserves legacy exports.
    // Do not merge live optical samples into historical respiratory bursts.
    struct LiveOpticalEvidence: Equatable, Codable {
        struct SlotCoverage: Equatable, Codable {
            // Only frames observed with this diagnostic schema; legacy totals
            // must not be interpreted as zero driven or dark slots.
            var observedFrames = 0
            var frames25Hz = 0
            var cleanDrivenSlots = 0
            var cleanDarkSlots = 0
            var framesWithTwoDrivenBlocks = 0
        }

        struct PulseVerification: Equatable, Codable {
            let attemptedWindows: Int
            let acceptedWindows: Int
            let lastAccepted: V20MultiChannelPulseEvidence.Candidate?

            init(_ engine: V20MultiChannelPulseEvidence) {
                attemptedWindows = engine.attemptedWindows
                acceptedWindows = engine.acceptedWindows
                lastAccepted = engine.lastAccepted
            }
        }

        var quality = Gen5V20DrainQuality()
        var cleanDriven25HzFrames = 0
        var slotCoverage: SlotCoverage? = nil
        var acquisitionReadiness: V20AcquisitionReadiness? = nil
        var pulseVerification: PulseVerification? = nil
    }
    private(set) var liveOpticalEvidence: LiveOpticalEvidence? = nil
    // A notification can produce several frames with loss in unknown order.
    // Keep their observations, but never join pairs across that error batch.
    private var liveOpticalReassemblyUncertain: Bool? = nil

    private mutating func interruptLiveOpticalAcquisition() {
        guard var evidence = liveOpticalEvidence, var readiness = evidence.acquisitionReadiness else { return }
        readiness.interruptStream()
        evidence.acquisitionReadiness = readiness
        liveOpticalEvidence = evidence
    }

    mutating func recordLiveOptical(_ record: Gen5V20Record,
                                    pulse: V20MultiChannelPulseEvidence? = nil) {
        var evidence = liveOpticalEvidence ?? LiveOpticalEvidence()
        evidence.quality.record(record)
        let qualified = record.clean25HzCoverage
        if qualified.drivenSlots > 0 { evidence.cleanDriven25HzFrames += 1 }
        var coverage = evidence.slotCoverage ?? LiveOpticalEvidence.SlotCoverage()
        coverage.observedFrames += 1
        if record.sampleRateHz == 25 { coverage.frames25Hz += 1 }
        coverage.cleanDrivenSlots += qualified.drivenSlots
        coverage.cleanDarkSlots += qualified.darkSlots
        if qualified.drivenBlocks >= 2 { coverage.framesWithTwoDrivenBlocks += 1 }
        evidence.slotCoverage = coverage
        var readiness = evidence.acquisitionReadiness ?? V20AcquisitionReadiness()
        if liveOpticalReassemblyUncertain == true { readiness.interruptStream() }
        readiness.record(record)
        if liveOpticalReassemblyUncertain == true { readiness.interruptStream() }
        evidence.acquisitionReadiness = readiness
        if let pulse { evidence.pulseVerification = LiveOpticalEvidence.PulseVerification(pulse) }
        liveOpticalEvidence = evidence
        recordDecoded("type43_v20")
    }

    mutating func recordLiveOpticalInterruption(_ pulse: V20MultiChannelPulseEvidence) {
        guard var evidence = liveOpticalEvidence else { return }
        evidence.pulseVerification = LiveOpticalEvidence.PulseVerification(pulse)
        liveOpticalEvidence = evidence
    }

    struct ProducerAttempt: Codable, Equatable {
        var startSequence: UInt8?
        var enableSequence: UInt8?
        var startResult: UInt8?
        var enableResult: UInt8?
        var decodedBefore = 0
        var parsedBefore = 0
    }

    private(set) var producerAttempt: ProducerAttempt?
    private(set) var dataSubscribed: Bool?
    private(set) var rawIMUStartRequested = false
    private(set) var rawIMUStartAcknowledged = false
    private(set) var rawIMUStartFailed = false
    private(set) var lastObservedRawIMUUnix: Int?
    // Phone receipt time is not a band sample timestamp. Optional preserves
    // compatibility with earlier diagnostic exports.
    private(set) var lastDedicatedIMUReceiptUnix: Int? = nil

    init(
        sessionTag: String = "session-1",
        firmwareRevision: String? = nil,
        hardwareRevision: String? = nil,
        modelNumber: String? = nil
    ) {
        self.sessionTag = sessionTag
        self.firmwareRevision = firmwareRevision
        self.hardwareRevision = hardwareRevision
        self.modelNumber = modelNumber
    }

    mutating func updateDeviceMetadata(
        firmwareRevision: String?,
        hardwareRevision: String?,
        modelNumber: String?
    ) {
        self.firmwareRevision = firmwareRevision
        self.hardwareRevision = hardwareRevision
        self.modelNumber = modelNumber
    }

    static func shortCharacteristicName(_ uuidString: String) -> String {
        let lower = uuidString.lowercased()
        switch lower {
        case "fd4b0003-cce1-4033-93ce-002d5875f58a": return "fd4b0003_cmd"
        case "fd4b0004-cce1-4033-93ce-002d5875f58a": return "fd4b0004_evt"
        case "fd4b0005-cce1-4033-93ce-002d5875f58a": return "fd4b0005_data"
        case "fd4b0007-cce1-4033-93ce-002d5875f58a": return "fd4b0007_memfault"
        case "2a37", "00002a37-0000-1000-8000-00805f9b34fb": return "2a37_hr"
        default:
            if lower.count >= 8 {
                return String(lower.prefix(8))
            }
            return lower.isEmpty ? "unknown" : lower
        }
    }

    static func hexType(_ type: UInt8) -> String {
        String(format: "0x%02X", Int(type))
    }

    mutating func recordNotificationChunk(characteristicUUID: String, byteCount: Int, wroteJSONL: Bool) {
        let charKey = Self.shortCharacteristicName(characteristicUUID)
        notificationChunksByCharacteristic[charKey, default: 0] += 1
        notificationBytesByCharacteristic[charKey, default: 0] += max(0, byteCount)
        if wroteJSONL { jsonlWrittenChunks += 1 }
    }

    mutating func recordReassemblyResult(
        characteristicUUID: String,
        framesProduced: Int,
        droppedBytesDelta: Int,
        badFramesDelta: Int
    ) {
        let charKey = Self.shortCharacteristicName(characteristicUUID)
        if framesProduced > 0 {
            reassembledFramesByCharacteristic[charKey, default: 0] += framesProduced
        }
        if droppedBytesDelta > 0 {
            reassemblyDroppedBytesByCharacteristic[charKey, default: 0] += droppedBytesDelta
        }
        if badFramesDelta > 0 {
            reassemblyBadFramesByCharacteristic[charKey, default: 0] += badFramesDelta
        }
        if charKey == "fd4b0005_data" {
            let uncertain = droppedBytesDelta > 0 || badFramesDelta > 0
            liveOpticalReassemblyUncertain = uncertain
            if uncertain { interruptLiveOpticalAcquisition() }
        }
    }

    mutating func recordParsedInner(characteristicUUID: String, inner: [UInt8], wroteJSONL: Bool) {
        guard let type = inner.first else { return }
        let charKey = Self.shortCharacteristicName(characteristicUUID)
        let typeHex = Self.hexType(type)
        let histVersion: Int? = (type == 0x2F && inner.count > 1) ? Int(inner[1]) : nil
        let key = InnerGroupKey(
            characteristic: charKey,
            packetType: typeHex,
            historicalVersion: histVersion,
            payloadLength: inner.count
        )
        parsedInnerCounts[key.rendered, default: 0] += 1
        parsedPacketTypeCounts[typeHex, default: 0] += 1
        if let histVersion {
            parsedHistoricalVersionCounts[histVersion, default: 0] += 1
        }
        parsedPayloadLengthCounts[inner.count, default: 0] += 1
        if byteEvidence == nil { byteEvidence = RawByteEvidence() }
        byteEvidence?.record(characteristic: charKey, inner: inner)
        if targetedWireCoverage == nil { targetedWireCoverage = TargetedSensorWireCoverage() }
        targetedWireCoverage?.record(characteristic: charKey, inner: inner, writerAccepted: wroteJSONL)
        if inner.count > 1, inner[1] == 21, type == 0x2B || type == 0x2F {
            if v21ReferenceWriterEvidence == nil { v21ReferenceWriterEvidence = V21ReferenceWriterEvidence() }
            v21ReferenceWriterEvidence?.record(inner, writerAccepted: wroteJSONL)
        }
        if charKey == "fd4b0005_data", type == 51 || type == 52 {
            if dedicatedIMUWireEvidence == nil { dedicatedIMUWireEvidence = DedicatedIMUWireEvidence() }
            dedicatedIMUWireEvidence?.record(inner)
        }
        if wroteJSONL {
            jsonlWrittenFrames += 1
        } else {
            jsonlSkippedFrames += 1
        }
    }

    mutating func recordDecoded(_ route: String, rawIMUUnix: Int? = nil) {
        decodedByRoute[route, default: 0] += 1
        if let rawIMUUnix {
            if let existing = lastObservedRawIMUUnix {
                lastObservedRawIMUUnix = max(existing, rawIMUUnix)
            } else {
                lastObservedRawIMUUnix = rawIMUUnix
            }
        }
    }

    /// Dedicated IMU layout is only a candidate. Record arrival separately
    /// from timestamps decoded from qualified band records.
    mutating func recordDedicatedIMUCandidate(packetType: UInt8, receivedAtUnix: Int) {
        guard packetType == 51 || packetType == 52 else { return }
        if dedicatedIMUWireEvidence == nil { dedicatedIMUWireEvidence = DedicatedIMUWireEvidence() }
        dedicatedIMUWireEvidence?.noteAccepted(packetType: packetType, receivedAtUnix: receivedAtUnix)
        recordDecoded(packetType == 51 ? "type51_raw" : "type52_raw")
        lastDedicatedIMUReceiptUnix = max(lastDedicatedIMUReceiptUnix ?? receivedAtUnix, receivedAtUnix)
    }

    /// Compatibility entry point for the same candidate receipt, counted once.
    mutating func recordDedicatedIMUAccepted(packetType: UInt8, receivedAtUnix: Int) {
        recordDedicatedIMUCandidate(packetType: packetType, receivedAtUnix: receivedAtUnix)
    }

    mutating func recordRejected(_ reason: String) {
        rejectedByRoute[reason, default: 0] += 1
        if reason == "type43_v20_invalid" { interruptLiveOpticalAcquisition() }
    }

    mutating func recordIMUStartRequested() {
        rawIMUStartRequested = true
        rawIMUStartAcknowledged = false
        rawIMUStartFailed = false
        producerAttempt = ProducerAttempt(decodedBefore: liveIMUDecoded, parsedBefore: liveIMUParsed)
    }

    mutating func recordDataSubscription(_ subscribed: Bool) {
        dataSubscribed = subscribed
    }

    private var liveIMUDecoded: Int {
        // Type 52 is historical IMU, not proof the live producer started.
        // Preserve its lifetime archive counters and general coverage report.
        decodedByRoute["type43_imu", default: 0] + decodedByRoute["type51_raw", default: 0]
    }

    private var liveIMUParsed: Int {
        parsedPacketTypeCounts["0x33", default: 0] + parsedPacketTypeCounts["0x34", default: 0]
            + decodedByRoute["type43_imu", default: 0]
            + rejectedByRoute["type43_imu_malformed", default: 0]    }

    mutating func recordProducerSend(opcode: UInt8, sequence: UInt8) {
        if producerAttempt == nil { recordIMUStartRequested() }
        if opcode == 0x51 { producerAttempt?.startSequence = sequence }
        else if opcode == 0x6a { producerAttempt?.enableSequence = sequence }
    }

    mutating func recordProducerResponse(_ response: BandCommandResult) {
        guard var attempt = producerAttempt else { return }
        if response.commandOpcode == 0x51 && attempt.startSequence == response.originSequence {
            attempt.startResult = response.resultCode
        } else if response.commandOpcode == 0x6a && attempt.enableSequence == response.originSequence {
            attempt.enableResult = response.resultCode
        } else { return }
        producerAttempt = attempt
        rawIMUStartFailed = [attempt.startResult, attempt.enableResult].compactMap { $0 }.contains { $0 != 1 }
        rawIMUStartAcknowledged = attempt.startResult == 1 && attempt.enableResult == 1
    }

    /// Independent of the lifetime aggregate. Historical V21/Type 52 frames
    /// and unrelated stop acknowledgements cannot satisfy a live attempt.
    var producerDiagnosis: String {
        guard let attempt = producerAttempt else { return "not_requested" }
        if liveIMUDecoded > attempt.decodedBefore { return "live_imu_observed" }
        if dataSubscribed == false { return "data_not_subscribed" }
        if rawIMUStartFailed { return "producer_command_rejected" }
        if liveIMUParsed > attempt.parsedBefore { return "raw_route_received_check_layout" }
        if rawIMUStartAcknowledged { return "both_commands_acked_no_live_imu" }
        if attempt.startSequence == nil || attempt.enableSequence == nil { return "producer_commands_not_both_sent" }
        return "awaiting_producer_responses"
    }

    mutating func recordIMUCommandResult(success: Bool) {
        if success {
            rawIMUStartAcknowledged = true
        } else {
            rawIMUStartFailed = true
        }
    }

    var totalDataNotifications: Int {
        notificationChunksByCharacteristic["fd4b0005_data", default: 0]
    }

    var totalDataReassemblyDrops: Int {
        reassemblyDroppedBytesByCharacteristic["fd4b0005_data", default: 0]
            + reassemblyBadFramesByCharacteristic["fd4b0005_data", default: 0]
    }

    /// Diagnoses the first pipeline stage where expected raw IMU frames (0x2B IMU, 0x33, 0x34, or 0x2F v20/21/22)
    /// are missing or dropped, without assuming ACK means packets arrived.
    func diagnoseRawIMUPipeline() -> MissingFrameStage {
        let imuDecoded = decodedByRoute["type43_imu", default: 0]
            + decodedByRoute["type51_raw", default: 0]
            + decodedByRoute["type52_raw", default: 0]
            + decodedByRoute["v21_hist", default: 0]
        if imuDecoded > 0 {
            return .observed
        }

        let imuParsedCount = parsedPacketTypeCounts["0x33", default: 0]
            + parsedPacketTypeCounts["0x34", default: 0]
            + parsedHistoricalVersionCounts[21, default: 0]
            + decodedByRoute["type43_imu", default: 0]
            + rejectedByRoute["type43_imu_malformed", default: 0]
            + rejectedByRoute["type51_invalid", default: 0]
            + rejectedByRoute["type52_invalid", default: 0]

        if rejectedByRoute["historical_outside_drain", default: 0] > 0
            && (parsedHistoricalVersionCounts[20, default: 0] > 0
                || parsedHistoricalVersionCounts[21, default: 0] > 0
                || parsedHistoricalVersionCounts[22, default: 0] > 0) {
            return .filteredOutsideDrain
        }

        if imuParsedCount > 0 {
            if jsonlWrittenFrames == 0 && jsonlSkippedFrames > 0 {
                return .rawJSONLInactiveOrWriteSkipped
            }
            return .decoderUnsupportedOrMalformed
        }

        if totalDataNotifications > 0 && totalDataReassemblyDrops > 0 {
            return .transportReassemblyOrCRCDrop
        }

        if rawIMUStartAcknowledged {
            return .notTransmittedAfterAck
        }
        return .notTransmitted
    }
}

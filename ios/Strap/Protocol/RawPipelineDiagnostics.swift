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
        return lastAttempt.map { now.timeIntervalSince($0) >= minimumInterval } ?? true
    }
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

    private(set) var jsonlWrittenChunks = 0
    private(set) var jsonlWrittenFrames = 0
    private(set) var jsonlSkippedFrames = 0

    private(set) var decodedByRoute: [String: Int] = [:]
    private(set) var rejectedByRoute: [String: Int] = [:]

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

    mutating func recordRejected(_ reason: String) {
        rejectedByRoute[reason, default: 0] += 1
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
        // Only the data characteristic's dedicated realtime route, or a
        // structurally decoded live IMU record, establishes this attempt's
        // motion-route observation. Unrecognized Type 43 can be non-IMU data.
        let dedicatedRealtime = parsedInnerCounts.reduce(0) { total, entry in
            total + (entry.key.hasPrefix("fd4b0005_data|0x33|") ? entry.value : 0)
        }
        return dedicatedRealtime + decodedByRoute["type43_imu", default: 0]
    }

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

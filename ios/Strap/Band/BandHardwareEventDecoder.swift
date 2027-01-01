import Foundation

/// Four-state wearing/contact status of the strap.
enum WristContactState: String, Equatable, Codable, CaseIterable {
    case unknown
    case onWrist
    case offWrist
    case uncertain
}

/// Decoded hardware event from Gen5 / MG events characteristic (fd4b0004).
struct BandHardwareEventPacket: Equatable {
    let rawOpcode: UInt8
    let rawEventID: UInt16
    let event: BandHardwareEvent?
    let timestamp: UInt32?
    let subsecQ15: UInt16?
    let payload: [UInt8]
    // The live decoder accepts transport tails; ordering evidence requires an exact frame.
    let sequenceRaw: UInt8?
    let hasExactFramedEnvelope: Bool
    let declaredBodyLength: Int?
    let envelopeComplete: Bool
    let isValidLiveMutation: Bool

    var isKnown: Bool { event != nil }

    var staticBinaryLabel: Whoop5810BinaryEvidence.Label? {
        Whoop5810BinaryEvidence.eventLabels[rawEventID]
    }

    init(
        rawOpcode: UInt8,
        rawEventID: UInt16? = nil,
        event: BandHardwareEvent?,
        timestamp: UInt32?,
        subsecQ15: UInt16? = nil,
        payload: [UInt8],
        sequenceRaw: UInt8? = nil,
        hasExactFramedEnvelope: Bool = false,
        declaredBodyLength: Int? = nil,
        envelopeComplete: Bool = true,
        isValidLiveMutation: Bool? = nil
    ) {
        self.rawOpcode = rawOpcode
        self.rawEventID = rawEventID ?? UInt16(rawOpcode)
        self.event = event
        self.timestamp = timestamp
        self.subsecQ15 = subsecQ15
        self.payload = payload
        self.sequenceRaw = sequenceRaw
        self.hasExactFramedEnvelope = hasExactFramedEnvelope
        self.declaredBodyLength = declaredBodyLength
        self.envelopeComplete = envelopeComplete
        self.isValidLiveMutation = isValidLiveMutation ?? (envelopeComplete && event != nil)
    }

    /// Decode inner payload after CRC-validated Format-1 frame extraction.
    ///
    /// Gen5 Format-1 EVENT packet (`inner[0] == 0x30 / 48`):
    /// - `inner[0]` == `0x30` (EVENT packet type)
    /// - `inner[1]` == packet sequence byte
    /// - `inner[2..3]` == 16-bit LE event ID (`u16`)
    /// - `inner[4..7]` == 4-byte Unix seconds (`u32 LE`)
    /// - `inner[8..9]` == subseconds in 1/32768 s (`u16 LE`)
    /// - `inner[10..11]` == declared body length (`u16 LE`)
    /// - `inner[12..<12+bodyLen]` == event-specific body
    static func decode(_ inner: [UInt8]) -> BandHardwareEventPacket? {
        guard !inner.isEmpty else { return nil }
        if inner[0] == 0x30 {
            guard inner.count >= 4 else { return nil }
            let eventID = UInt16(inner[2]) | (UInt16(inner[3]) << 8)
            let opcode = inner[2]
            let resolvedEvent = UInt8(exactly: eventID).flatMap { BandHardwareEvent(rawValue: $0) }
            var ts: UInt32? = nil
            if inner.count >= 8 {
                ts = UInt32(inner[4])
                    | (UInt32(inner[5]) << 8)
                    | (UInt32(inner[6]) << 16)
                    | (UInt32(inner[7]) << 24)
            }
            let subsec: UInt16? = inner.count >= 10
                ? (UInt16(inner[8]) | (UInt16(inner[9]) << 8))
                : nil
            let payload: [UInt8]
            let declaredLen: Int?
            let complete: Bool
            if inner.count >= 12 {
                let declaredBodyLen = Int(UInt16(inner[10]) | (UInt16(inner[11]) << 8))
                declaredLen = declaredBodyLen
                complete = inner.count >= 12 + declaredBodyLen
                let bodyEnd = min(inner.count, 12 + declaredBodyLen)
                payload = Array(inner[12..<bodyEnd])
            } else if inner.count > 8 {
                declaredLen = nil
                complete = false
                payload = Array(inner.dropFirst(8))
            } else {
                declaredLen = nil
                complete = false
                payload = []
            }
            var validEnums = complete && resolvedEvent != nil
            if complete && (eventID == 110 || eventID == 117) {
                if eventID == 110 {
                    validEnums = payload.count == 8 && payload[0] == 1 && payload[2] <= 1
                } else {
                    validEnums = payload.count == 4 && payload[0] == 1 && payload[1] <= 3
                }
            }
            return BandHardwareEventPacket(
                rawOpcode: opcode,
                rawEventID: eventID,
                event: resolvedEvent,
                timestamp: ts,
                subsecQ15: subsec,
                payload: payload,
                sequenceRaw: inner[1],
                hasExactFramedEnvelope: declaredLen.map { inner.count == 12 + $0 } ?? false,
                declaredBodyLength: declaredLen,
                envelopeComplete: complete,
                isValidLiveMutation: validEnums
            )
        } else if inner[0] == 0x36 {
            // Puffin battery-pack event frames use PacketType 0x36 (handled separately).
            return nil
        } else {
            // Direct/legacy single-byte event notification fallback
            let opcode = inner[0]
            let payload = inner.count > 1 ? Array(inner.dropFirst(1)) : []
            let candidate = BandHardwareEvent(rawValue: opcode)
            // These IDs overlap other packet namespaces. Recognize them only
            // in the explicit framed 0x30 event envelope, not legacy bytes.
            let event = candidate?.sensorIntegrityDiagnostic == nil ? candidate : nil
            let legacyComplete = inner.count == 1
            return BandHardwareEventPacket(
                rawOpcode: opcode,
                rawEventID: UInt16(opcode),
                event: event,
                timestamp: nil,
                subsecQ15: nil,
                payload: payload,
                declaredBodyLength: nil,
                envelopeComplete: legacyComplete,
                isValidLiveMutation: legacyComplete && event != nil
            )
        }
    }

    /// Diagnostic-only structured decode for verified framed `0x30` firmware events.
    /// Does not mutate wear state, sleep staging, or history synchronization state.
    /// Event 124 (`RAW_SESSION_STATE`) payload remains intentionally opaque.
    func decodeDetail() -> BandHardwareEventDetail? {
        guard timestamp != nil else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(payload[i]) | (UInt16(payload[i + 1]) << 8) }
        func i16(_ i: Int) -> Int16 { Int16(bitPattern: u16(i)) }
        func u32(_ i: Int) -> UInt32 {
            UInt32(payload[i]) | (UInt32(payload[i + 1]) << 8)
                | (UInt32(payload[i + 2]) << 16) | (UInt32(payload[i + 3]) << 24)
        }
        func f32(_ i: Int) -> Float { Float(bitPattern: u32(i)) }

        switch rawEventID {
        case 61 where payload.count == 40 && payload[0] == 2:
            return .bootDeviceInfo(
                firmwareVersion: "\(payload[26]).\(payload[27]).\(payload[28]).\(payload[29])",
                sigprocVersion: "\(payload[33]).\(payload[34]).\(payload[35])"
            )
        case 62 where payload.count == 28 && payload[0] == 2:
            return .bootCounter(bootCount: u32(20))
        case 63 where payload.count == 12 && payload[0] == 3:
            return .extendedFuelGauge(
                currentMA: (Double(i16(1)) * 0.01 * 100).rounded() / 100,
                averageCurrentMA: (Double(i16(3)) * 0.01 * 100).rounded() / 100,
                tempAC: (Double(u16(5)) * 0.1 * 10).rounded() / 10,
                tempBC: (Double(u16(7)) * 0.1 * 10).rounded() / 10,
                remainingMAH: (Double(u16(9)) * 0.1 * 10).rounded() / 10
            )
        case 110 where payload.count == 8 && payload[0] == 1:
            return .chargerStatusReport(charging: payload[2] != 0, chargerStatus: payload[3])
        case 112 where payload.count == 20 && payload[0] == 1:
            return .rebootReason(preRebootReason: u16(12))
        case 117 where envelopeComplete && payload.count == 4 && payload[0] == 1 && payload[1] <= 3:
            return .chargerStatusChanged(chargerStatus: payload[1], charging: payload[1] != 0)
        case 120 where payload.count == 32 && payload[0] == 1:
            let sec = u16(4)
            let rawSkin = payload[28]
            return .wearDetect(BandWearDetectDiagnostic(
                fromCode: payload[1],
                toCode: payload[2],
                reason: payload[3],
                secondsInState: sec,
                secondsCapped: sec == UInt16.max,
                optIRNear: Double(payload[6]) * 0.125,
                optIRRatio: Double(payload[7]) * 0.25,
                optAmbient: Double(payload[8]) * 0.0625,
                sleepFlag: payload[9],
                recordCount: payload[10],
                rangeStability: f32(11),
                orientChanges60: payload[16],
                accelX: Double(payload[19]) * 0.015625,
                accelY: Double(payload[20]) * 0.015625,
                hrWindowCount: payload[22],
                hrPeak: Double(payload[23]) * 0.5,
                hrPeakDeviation: Double(payload[24]) * 0.5,
                harmonicShare: Double(payload[25]) * 0.0078125,
                skinTempC: rawSkin == 0 ? nil : ((10.0 + Double(rawSkin) * 0.125) * 1000).rounded() / 1000,
                hrCount: payload[30]
            ))
        default:
            return nil
        }
    }
}

/// Narrow gate for timestamped 09/0A contradictions, not a wear detector.
struct ExplicitOffEventFence {
    struct Scope: Equatable {
        let peer: UUID
        let generation: UInt64
        let clockRevision: Int
    }
    private(set) var epoch: UInt64 = 0
    // Independent of clock-qualified chronological ordering. Keep a bounded
    // receipt window per era; replacing this fence on link reset clears it.
    private var wristReceiptEpoch: UInt64 = 0
    private var wristReceipts: [BandHardwareEventPacket] = []

    mutating func admitWristReceipt(_ packet: BandHardwareEventPacket) -> Bool {
        guard packet.event == .wristOn || packet.event == .wristOff,
              packet.hasExactFramedEnvelope, packet.payload.isEmpty,
              let timestamp = packet.timestamp, timestamp > 0,
              packet.subsecQ15 != nil, packet.sequenceRaw != nil else { return true }
        if wristReceiptEpoch != epoch {
            wristReceiptEpoch = epoch
            wristReceipts.removeAll(keepingCapacity: true)
        }
        guard !wristReceipts.contains(packet) else { return false }
        wristReceipts.append(packet)
        if wristReceipts.count > 32 { wristReceipts.removeFirst() }
        return true
    }

    private var offRevision: UInt64 = 0
    var currentOffRevision: UInt64? { off == nil ? nil : offRevision }
    private var anchor: (scope: Scope, unix: UInt32, subsecQ15: UInt16, uptime: TimeInterval, requestedAfterOff: UInt64?, retryAnchorID: UUID)?
    private var off: (scope: Scope?, tick: UInt64?, uptime: TimeInterval)?

    // Called only by the correlated HELLO / GET_CLOCK completion for this peer.
    mutating func noteClock(scope: Scope?, unix: UInt32, subsecQ15: UInt16? = nil, uptime: TimeInterval, plausible: Bool, requestedAfterOff: UInt64? = nil) {
        guard let scope, plausible && unix != 0, (subsecQ15.map { $0 < 32768 } ?? true) else { invalidateClock(uptime: uptime); return }
        if let old = anchor, old.scope != scope || unix < old.unix { epoch &+= 1 }
        if let prior = off, let tick = prior.tick, scope == prior.scope, UInt64(unix) < tick / 32768 {
            epoch &+= 1
            // A correlated clock read has positively demonstrated an era change.
            off = (nil, nil, prior.uptime)
        }
        // Unknown fractional time remains the conservative whole-second bound.
        anchor = (scope, unix, subsecQ15 ?? 0, uptime, requestedAfterOff, UUID())
    }

    /// Read-only scheduling observation of the existing correlated band clock.
    /// A new anchor gets a new identity even when the legacy fence epoch does
    /// not change, so an early retry can never mix clock observations.
    func retryWakeClockObservation(scope: Scope?, uptime: TimeInterval) -> (anchorID: UUID, tick: UInt64)? {
        guard let scope, let anchor, anchor.scope == scope, anchor.unix != 0,
              uptime.isFinite, anchor.uptime.isFinite, anchor.uptime >= 0,
              uptime >= anchor.uptime else { return nil }
        let deviceNow = Double(anchor.unix) + Double(anchor.subsecQ15) / 32768 + (uptime - anchor.uptime)
        let ticks = (deviceNow * 32768).rounded(.down)
        let maximum = Double(UInt64(UInt32.max) * 32768 + 32767)
        guard ticks.isFinite, ticks > 0, ticks <= maximum else { return nil }
        return (anchor.retryAnchorID, UInt64(ticks))
    }

    func tick(_ packet: BandHardwareEventPacket, scope: Scope?, uptime: TimeInterval) -> UInt64? {
        guard let scope, let anchor, anchor.scope == scope, uptime.isFinite, uptime >= anchor.uptime,
              packet.hasExactFramedEnvelope, let ts = packet.timestamp, ts != 0,
              let sub = packet.subsecQ15, sub < 32768 else { return nil }
        // A correlated device-clock anchor can have a small offset from the phone.
        let deviceNow = Double(anchor.unix) + Double(anchor.subsecQ15) / 32768 + (uptime - anchor.uptime)
        guard Double(ts) + Double(sub) / 32768 <= deviceNow else { return nil }
        return UInt64(ts) * 32768 + UInt64(sub)
    }

    mutating func observeClockMarker(_ packet: BandHardwareEventPacket, scope: Scope?, uptime: TimeInterval) {
        guard packet.event == .rtcLost || packet.event == .setRTC || packet.event == .boot,
              let t = tick(packet, scope: scope, uptime: uptime), let anchor,
              t >= UInt64(anchor.unix) * 32768 + UInt64(anchor.subsecQ15) else { return }
        invalidateClock(uptime: uptime)
    }

    mutating func recordOff(scope: Scope?, tick: UInt64?, uptime: TimeInterval) {
        offRevision &+= 1
        off = (scope, tick, uptime)
    }

    func allowsOn(scope: Scope?, tick: UInt64?) -> Bool {
        guard let off else { return true }  // No explicit event OFF to contradict.
        guard let scope, let tick, let anchor, anchor.scope == scope else { return false }
        if scope == off.scope, let prior = off.tick { return tick > prior }
        // No usable OFF tick or a changed clock era. Only evidence generated
        // strictly after a fresh, post-OFF clock exchange can resolve the order.
        return anchor.requestedAfterOff == offRevision && anchor.uptime >= off.uptime
            && tick / 32768 > UInt64(anchor.unix)
    }

    mutating func invalidateClock(uptime: TimeInterval) {
        epoch &+= 1
        anchor = nil
        if off != nil { recordOff(scope: nil, tick: nil, uptime: uptime) }  // Invalidation cannot clear OFF.
    }

    mutating func clearOff() { off = nil }
}

/// Diagnostic-only structured details for verified Gen5/MG `0x30` hardware events.
/// Provenance: cross-checked against public OpenHoop MG 50.43.2.0 console-matched evidence.
/// Ambient vs cell temperature labels (Event 63) are owner-supplied only and kept neutral.
struct BandWearDetectDiagnostic: Equatable {
    enum StateLabel: String, Equatable {
        case boot
        case onWristUnconfirmed
        case onWrist
        case offWrist
        case unknown

        init(code: UInt8) {
            switch code {
            case 0: self = .boot
            case 1: self = .onWristUnconfirmed
            case 2: self = .onWrist
            case 3: self = .offWrist
            default: self = .unknown
            }
        }
    }

    let fromCode: UInt8
    let toCode: UInt8
    let reason: UInt8
    let secondsInState: UInt16
    let secondsCapped: Bool
    let optIRNear: Double
    let optIRRatio: Double
    let optAmbient: Double
    let sleepFlag: UInt8
    let recordCount: UInt8
    let rangeStability: Float
    let orientChanges60: UInt8
    let accelX: Double
    let accelY: Double
    let hrWindowCount: UInt8
    let hrPeak: Double
    let hrPeakDeviation: Double
    let harmonicShare: Double
    let skinTempC: Double?
    let hrCount: UInt8

    var fromState: StateLabel { StateLabel(code: fromCode) }
    var toState: StateLabel { StateLabel(code: toCode) }
}

enum BandHardwareEventDetail: Equatable {
    case bootDeviceInfo(firmwareVersion: String, sigprocVersion: String)
    case bootCounter(bootCount: UInt32)
    case extendedFuelGauge(
        currentMA: Double,
        averageCurrentMA: Double,
        tempAC: Double,
        tempBC: Double,
        remainingMAH: Double
    )
    case chargerStatusReport(charging: Bool, chargerStatus: UInt8)
    case rebootReason(preRebootReason: UInt16)
    case chargerStatusChanged(chargerStatus: UInt8, charging: Bool)
    case wearDetect(BandWearDetectDiagnostic)
}

/// Decoded Puffin battery-pack telemetry event (`inner[0] == 0x36 / 54`).
struct PuffinPackEvent: Equatable {
    let subEventID: UInt16
    let strapUnix: UInt32?
    let subsecQ15: UInt16?
    let batteryPercent: Double?
    let serial: String?
    let btAddress: String?
    let envelopeComplete: Bool

    static func decode(_ inner: [UInt8]) -> PuffinPackEvent? {
        guard inner.count >= 12, inner[0] == 0x36 else { return nil }
        let subEventID = UInt16(inner[2]) | (UInt16(inner[3]) << 8)
        let unix = UInt32(inner[4]) | (UInt32(inner[5]) << 8) | (UInt32(inner[6]) << 16) | (UInt32(inner[7]) << 24)
        let subsec = UInt16(inner[8]) | (UInt16(inner[9]) << 8)
        let bodyLen = Int(UInt16(inner[10]) | (UInt16(inner[11]) << 8))
        let complete = inner.count >= 12 + bodyLen
        guard complete else {
            return PuffinPackEvent(
                subEventID: subEventID,
                strapUnix: unix,
                subsecQ15: subsec,
                batteryPercent: nil,
                serial: nil,
                btAddress: nil,
                envelopeComplete: false
            )
        }
        let body = Array(inner[12..<(12 + bodyLen)])

        var pct: Double? = nil
        var serial: String? = nil
        var btAddr: String? = nil
        if subEventID == 0x0002, body.count >= 4 {
            let tenths = Int(body[1]) | (Int(body[2]) << 8)
            let candidate = Double(tenths) / 10.0
            if (0.0...100.0).contains(candidate) { pct = candidate }
        } else if subEventID == 0x0014, body.count >= 32 {
            let serialBytes = body[2..<18].prefix { $0 != 0 }
            if !serialBytes.isEmpty, let s = String(bytes: serialBytes, encoding: .ascii) {
                serial = s
            }
            btAddr = body[18..<24].map { String(format: "%02x", $0) }.joined(separator: ":")
            let tenths = Int(body[30]) | (Int(body[31]) << 8)
            let candidate = Double(tenths) / 10.0
            if (0.0...100.0).contains(candidate) { pct = candidate }
        }
        return PuffinPackEvent(
            subEventID: subEventID,
            strapUnix: unix,
            subsecQ15: subsec,
            batteryPercent: pct,
            serial: serial,
            btAddress: btAddr,
            envelopeComplete: true
        )
    }
}

/// Decoded telemetry status envelope packet from Gen5 / MG hardware (`0x30`).
///
/// Supports:
/// - `eid = 3 (BATTERY_LEVEL)`: `inner[12] == 2` revision marker, `u32@13` tenths %,
///   `u32@17` cell millivolts (2500...4500 mV), `inner[21] != 0` charging flag.
///   (`inner[16..17]` belongs to SoC high byte + millivolts LSB, NOT wrist contact.)
/// - `eid = 29 (STRAP_CONDITION_REPORT)`: `u32@12` pagesBehind, `u16@18` tenths %,
///   `inner[21] != 0` charging flag, `inner[22]` raw wrist condition tri-state.
struct WhoopStatusPacket: Equatable {
    let rawBatteryTenths: Int?
    let batteryPercent: Double?
    let batteryMV: Int?
    let isCharging: Bool?
    let wristStateRaw: UInt16?
    let contactState: WristContactState
    let conditionPagesBehind: Int?
    let conditionWristStateRaw: UInt8?
    let envelopeComplete: Bool

    init(
        rawBatteryTenths: Int?,
        batteryPercent: Double?,
        batteryMV: Int? = nil,
        isCharging: Bool?,
        wristStateRaw: UInt16?,
        contactState: WristContactState,
        conditionPagesBehind: Int? = nil,
        conditionWristStateRaw: UInt8? = nil,
        envelopeComplete: Bool = true
    ) {
        self.rawBatteryTenths = rawBatteryTenths
        self.batteryPercent = batteryPercent
        self.batteryMV = batteryMV
        self.isCharging = isCharging
        self.wristStateRaw = wristStateRaw
        self.contactState = contactState
        self.conditionPagesBehind = conditionPagesBehind
        self.conditionWristStateRaw = conditionWristStateRaw
        self.envelopeComplete = envelopeComplete
    }

    static func decode(_ inner: [UInt8]) -> WhoopStatusPacket? {
        guard inner.count >= 12, inner[0] == 0x30 else { return nil }
        let eventID = UInt16(inner[2]) | (UInt16(inner[3]) << 8)

        let declaredLen = Int(UInt16(inner[10]) | (UInt16(inner[11]) << 8))
        let complete = inner.count >= 12 + declaredLen

        if eventID == 0x0003 {
            guard inner.count >= 17, inner[12] == 0x02 else { return nil }
            let socRaw = UInt32(inner[13])
                | (UInt32(inner[14]) << 8)
                | (UInt32(inner[15]) << 16)
                | (UInt32(inner[16]) << 24)
            guard socRaw <= 1000 else { return nil }
            let tenths = Int(socRaw)
            let batteryPct = Double(tenths) / 10.0

            var mv: Int? = nil
            if inner.count >= 21 {
                let rawMV = UInt32(inner[17])
                    | (UInt32(inner[18]) << 8)
                    | (UInt32(inner[19]) << 16)
                    | (UInt32(inner[20]) << 24)
                if (2500...4500).contains(rawMV) {
                    mv = Int(rawMV)
                }
            }
            let charging: Bool?
            if inner.count >= 22 {
                switch inner[21] {
                case 0: charging = false
                case 1: charging = true
                default: charging = nil
                }
            } else {
                charging = nil
            }
            return WhoopStatusPacket(
                rawBatteryTenths: tenths,
                batteryPercent: batteryPct,
                batteryMV: mv,
                isCharging: charging,
                wristStateRaw: nil,
                contactState: .unknown,
                envelopeComplete: complete
            )
        } else if eventID == 0x001D, inner.count >= 20 {
            let pagesBehind = Int(
                UInt32(inner[12])
                    | (UInt32(inner[13]) << 8)
                    | (UInt32(inner[14]) << 16)
                    | (UInt32(inner[15]) << 24)
            )
            let socRaw = Int(inner[18]) | (Int(inner[19]) << 8)
            let tenths = socRaw <= 1000 ? socRaw : nil
            let batteryPct = tenths.map { Double($0) / 10.0 }
            let charging: Bool?
            if inner.count >= 22 {
                switch inner[21] {
                case 0: charging = false
                case 1: charging = true
                default: charging = nil
                }
            } else {
                charging = nil
            }
            let wristCondRaw: UInt8? = inner.count >= 23 ? inner[22] : nil
            return WhoopStatusPacket(
                rawBatteryTenths: tenths,
                batteryPercent: batteryPct,
                batteryMV: nil,
                isCharging: charging,
                wristStateRaw: nil,
                contactState: .unknown,
                conditionPagesBehind: pagesBehind,
                conditionWristStateRaw: wristCondRaw,
                envelopeComplete: complete
            )
        }
        return nil
    }
}


/// Source-order telemetry only. The shared byte sequence cannot prove packet
/// loss or event order, and history-clock availability is not RTC calibration.
/// No decision from this type is applied to wearing, scoring, or history.
struct ContactEventShadow: Equatable {
    enum Verdict: String, Equatable {
        case first, newer, incomparable
        case sourceTimeRegression = "source_time_regression"
        case contradictorySourceRegression = "contradictory_source_regression"
        case sameTickConflict = "same_tick_conflict"
        case repeatCompatible = "repeat_compatible"
        case sameTickCompatible = "same_tick_compatible"
    }

    struct Observation: Equatable {
        let eventID: UInt16
        let sequenceRaw: UInt8?
        let unix: UInt32?
        let subsecQ15: UInt16?
        let receivedAt: Date
        let generation: UInt64?
        let clockRevision: Int?

        var tick: UInt64? {
            guard let unix, unix > 0, let subsecQ15, subsecQ15 < 32768 else { return nil }
            return UInt64(unix) * 32768 + UInt64(subsecQ15)
        }
    }

    // Keep the peer only as a private comparison scope. Never export its ID.
    private struct Scope: Equatable {
        let peer: UUID
        let generation: UInt64
        let revision: Int
    }

    private var scope: Scope?
    private var frontier: Observation?
    private(set) var last: Observation?

    @discardableResult
    mutating func observe(_ packet: BandHardwareEventPacket, at receivedAt: Date,
                          peer: UUID?, generation: UInt64?, clockRevision: Int?,
                          clockAvailable: Bool) -> Verdict? {
        let row = Observation(eventID: packet.rawEventID, sequenceRaw: packet.sequenceRaw,
                              unix: packet.timestamp, subsecQ15: packet.subsecQ15,
                              receivedAt: receivedAt, generation: generation, clockRevision: clockRevision)
        last = row
        let nextScope: Scope?
        if let peer, let generation, let clockRevision {
            nextScope = Scope(peer: peer, generation: generation, revision: clockRevision)
        } else {
            nextScope = nil
        }
        let qualifiedClockEvent = packet.hasExactFramedEnvelope && [13, 15, 16].contains(Int(row.eventID))
        if nextScope != scope || !clockAvailable || qualifiedClockEvent {
            scope = nextScope
            frontier = nil
        }
        guard row.eventID == 9 || row.eventID == 10 else { return nil }
        // The reference emits an empty contact body. Retain other forms as
        // observations, without guessing their chronology or semantics.
        guard nextScope != nil, clockAvailable, packet.hasExactFramedEnvelope, packet.payload.isEmpty,
              row.sequenceRaw != nil, let tick = row.tick else { return .incomparable }
        guard let previous = frontier, let previousTick = previous.tick else {
            frontier = row
            return .first
        }
        if tick < previousTick {
            return row.eventID == previous.eventID ? .sourceTimeRegression : .contradictorySourceRegression
        }
        if tick == previousTick {
            if row.eventID != previous.eventID { return .sameTickConflict }
            return row.sequenceRaw == previous.sequenceRaw ? .repeatCompatible : .sameTickCompatible
        }
        frontier = row
        return .newer
    }
}


/// Bounded, connection-local transport diagnostics. Counts are observations,
/// not unique sensor records. No raw ECG or crash payload. Peer identity in
/// contact shadow is a private comparison scope, not an exported observation.
struct RemainingNativeRoutes: Equatable {
    private(set) var memfaultChunks = 0
    private(set) var memfaultBytes = 0
    private(set) var type43Frames = 0
    private(set) var type51Frames = 0
    private(set) var type52Frames = 0
    private(set) var ecgPackets = 0
    private(set) var lastECGSampleCount: Int?
    private(set) var lastECGReceivedAt: Date?
    private(set) var hardwareEvents = 0
    private(set) var lastEventOpcode: UInt8?
    private(set) var lastEventReceivedAt: Date?
    private(set) var contactShadow = ContactEventShadow()
    private(set) var unknownHardwareEvents = 0
    private(set) var advertised08 = false
    private(set) var advertised09 = false
    private(set) var characteristicsChecked = false

    mutating func recordMemfaultChunk(bytes: Int) {
        guard bytes > 0 else { return }
        memfaultChunks += 1
        memfaultBytes += bytes
    }

    mutating func recordDataType(_ type: UInt8) {
        if type == 0x2B { type43Frames += 1 }
        if type == 0x33 { type51Frames += 1 }
        if type == 0x34 { type52Frames += 1 }
    }

    mutating func recordECG(_ packet: MGEcgPacket, at date: Date) {
        guard !packet.samples.isEmpty else { return }
        ecgPackets += 1
        lastECGSampleCount = packet.samples.count
        lastECGReceivedAt = date
    }

    mutating func observeFramedEvent(_ packet: BandHardwareEventPacket, at date: Date,
                                      peer: UUID?, generation: UInt64?, clockRevision: Int?,
                                      clockAvailable: Bool) -> ContactEventShadow.Verdict? {
        contactShadow.observe(packet, at: date, peer: peer, generation: generation,
                              clockRevision: clockRevision, clockAvailable: clockAvailable)
    }

    mutating func recordEvent(_ packet: BandHardwareEventPacket, at date: Date) {
        hardwareEvents += 1
        if !packet.isKnown { unknownHardwareEvents += 1 }
        lastEventOpcode = packet.rawOpcode
        lastEventReceivedAt = date
    }

    mutating func recordCharacteristicDiscovery(found08: Bool, found09: Bool) {
        characteristicsChecked = true
        advertised08 = advertised08 || found08
        advertised09 = advertised09 || found09
    }
}

// Exact inline strings from the original encrypted WHOOP executable.
// Static labels are not proof of Gen5 wire semantics or command arguments.
enum Whoop5810BinaryEvidence {
    struct Label: Equatable {
        let text: String
        let fileOffset: Int
    }
    static let sourceSHA256 = "f241025f5fef08612f1dc21a05c0b7d6ba1680f6f272bdcc592f2f07148886b8"
    static let eventLabels: [UInt16: Label] = [
        1: Label(text: "Error", fileOffset: 0xb55ff50),
        2: Label(text: "Console Event", fileOffset: 0xb55ff68),
        3: Label(text: "Battery Level", fileOffset: 0xb55ff80),
        4: Label(text: "System Control", fileOffset: 0xb55ff98),
        5: Label(text: "External 5V ON", fileOffset: 0xb55ffb0),
        6: Label(text: "External 5V OFF", fileOffset: 0xb55ffc8),
        7: Label(text: "Charging ON", fileOffset: 0xb55ffe0),
        8: Label(text: "Charging OFF", fileOffset: 0xb55fff8),
        9: Label(text: "Wrist ON", fileOffset: 0xb560010),
        10: Label(text: "Wrist OFF", fileOffset: 0xb560028),
        11: Label(text: "BLE CONNECTED", fileOffset: 0xb560040),
        13: Label(text: "RTC LOST", fileOffset: 0xb560070),
        15: Label(text: "Boot Event", fileOffset: 0xb5600a0),
        16: Label(text: "Set RTC", fileOffset: 0xb5600b8),
        18: Label(text: "Pairing Mode", fileOffset: 0xb5600e8),
        23: Label(text: "BLE Bonded", fileOffset: 0xb560160),
        26: Label(text: "Trim all data", fileOffset: 0xb5601a8),
        30: Label(text: "Boot Report", fileOffset: 0xb560208),
        35: Label(text: "IMU Reset", fileOffset: 0xb560280),
        36: Label(text: "AFE Reset", fileOffset: 0xb560298),
        39: Label(text: "Shipmode Boot", fileOffset: 0xb5602e0),
        43: Label(text: "BLE Reset", fileOffset: 0xb560340),
        44: Label(text: "BLE System ON", fileOffset: 0xb560358),
        48: Label(text: "Reboot CMD", fileOffset: 0xb5603b8),
        49: Label(text: "Power Cycle CMD", fileOffset: 0xb5603d0),
        56: Label(text: "Strap Alarm Set", fileOffset: 0xb560478),
        61: Label(text: "Version Info", fileOffset: 0xb5604f0),
        101: Label(text: "Capsense Reset", fileOffset: 0xb560640),
        103: Label(text: "Wrist On Event", fileOffset: 0xb560670),
        104: Label(text: "Wrist Off Event", fileOffset: 0xb560688),
        105: Label(text: "Max Capacity", fileOffset: 0xb5606a0),
        106: Label(text: "IMU Cal Data", fileOffset: 0xb5606b8),
        109: Label(text: "BPK Info", fileOffset: 0xb560700),
        113: Label(text: "ECG Enabled", fileOffset: 0xb560760),
        114: Label(text: "ECG Disabled", fileOffset: 0xb560778),
        115: Label(text: "Gyro Enabled", fileOffset: 0xb560790),
        116: Label(text: "Gyro Disabled", fileOffset: 0xb5607a8),
        117: Label(text: "Charging Mode", fileOffset: 0xb5607c0),
    ]
    static let commandLabels: [UInt16: Label] = [
        1: Label(text: "Link Valid", fileOffset: 0xb560858),
        10: Label(text: "Set Clock", fileOffset: 0xb5608e8),
        11: Label(text: "Get Clock", fileOffset: 0xb560900),
        25: Label(text: "Force Trim", fileOffset: 0xb560990),
        29: Label(text: "Reboot Strap", fileOffset: 0xb5609a8),
        34: Label(text: "Get Data Range", fileOffset: 0xb5609d8),
        35: Label(text: "Hello Packet", fileOffset: 0xb5609f0),
        36: Label(text: "Start FW Load", fileOffset: 0xb560a08),
        37: Label(text: "Load FW Data", fileOffset: 0xb560a20),
        63: Label(text: "Set RT Raw", fileOffset: 0xb560a80),
        66: Label(text: "Set Alarm Time", fileOffset: 0xb560a98),
        67: Label(text: "Get Alarm Time", fileOffset: 0xb560ab0),
        68: Label(text: "Run Alarm", fileOffset: 0xb560ac8),
        69: Label(text: "Disable Alarm", fileOffset: 0xb560ae0),
        83: Label(text: "Verify FW Image", fileOffset: 0xb560af8),
        96: Label(text: "Enter HF Hist", fileOffset: 0xb560b10),
        97: Label(text: "Exit HF Hist", fileOffset: 0xb560b28),
        102: Label(text: "Enable BLE UART", fileOffset: 0xb560b40),
        106: Label(text: "Set RT IMU", fileOffset: 0xb560b70),
        109: Label(text: "ECG Control", fileOffset: 0xb560b88),
        116: Label(text: "Next DevConfig", fileOffset: 0xb560bd0),
        117: Label(text: "Start FF Xchg", fileOffset: 0xb560be8),
        120: Label(text: "FF Value Set", fileOffset: 0xb560c30),
        126: Label(text: "RT ECG Raw", fileOffset: 0xb560c78),
        142: Label(text: "Start FW Update", fileOffset: 0xb560c90),
        143: Label(text: "Load Firmware", fileOffset: 0xb560ca8),
        145: Label(text: "Get Hello", fileOffset: 0xb560cd8),
        146: Label(text: "Set Clock", fileOffset: 0xb560cf0),
        147: Label(text: "Get Clock", fileOffset: 0xb560d08),
        150: Label(text: "Toggle Gyro", fileOffset: 0xb560d50),
        159: Label(text: "Lock Strap", fileOffset: 0xb560de0),
    ]
}

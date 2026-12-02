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

    var isKnown: Bool { event != nil }

    init(
        rawOpcode: UInt8,
        rawEventID: UInt16? = nil,
        event: BandHardwareEvent?,
        timestamp: UInt32?,
        subsecQ15: UInt16? = nil,
        payload: [UInt8]
    ) {
        self.rawOpcode = rawOpcode
        self.rawEventID = rawEventID ?? UInt16(rawOpcode)
        self.event = event
        self.timestamp = timestamp
        self.subsecQ15 = subsecQ15
        self.payload = payload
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
            guard inner.count >= 3 else { return nil }
            let eventID: UInt16 = inner.count >= 4
                ? (UInt16(inner[2]) | (UInt16(inner[3]) << 8))
                : UInt16(inner[2])
            let opcode = inner[2]
            let resolvedEvent = BandHardwareEvent(rawValue: opcode)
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
            if inner.count > 12 {
                let declaredBodyLen = Int(UInt16(inner[10]) | (UInt16(inner[11]) << 8))
                let bodyEnd = min(inner.count, 12 + declaredBodyLen)
                payload = Array(inner[12..<bodyEnd])
            } else if inner.count > 8 {
                payload = Array(inner.dropFirst(8))
            } else {
                payload = []
            }
            return BandHardwareEventPacket(
                rawOpcode: opcode,
                rawEventID: eventID,
                event: resolvedEvent,
                timestamp: ts,
                subsecQ15: subsec,
                payload: payload
            )
        } else if inner[0] == 0x36 {
            // Puffin battery-pack event frames use PacketType 0x36 (handled separately).
            return nil
        } else {
            // Direct/legacy single-byte event notification fallback
            let opcode = inner[0]
            let payload = inner.count > 1 ? Array(inner.dropFirst(1)) : []
            return BandHardwareEventPacket(
                rawOpcode: opcode,
                rawEventID: UInt16(opcode),
                event: BandHardwareEvent(rawValue: opcode),
                timestamp: nil,
                subsecQ15: nil,
                payload: payload
            )
        }
    }
}

/// Decoded Puffin battery-pack telemetry event (`inner[0] == 0x36 / 54`).
struct PuffinPackEvent: Equatable {
    let subEventID: UInt16
    let strapUnix: UInt32?
    let subsecQ15: UInt16?
    let batteryPercent: Double?
    let serial: String?
    let btAddress: String?

    static func decode(_ inner: [UInt8]) -> PuffinPackEvent? {
        guard inner.count >= 12, inner[0] == 0x36 else { return nil }
        let subEventID = UInt16(inner[2]) | (UInt16(inner[3]) << 8)
        let unix = UInt32(inner[4]) | (UInt32(inner[5]) << 8) | (UInt32(inner[6]) << 16) | (UInt32(inner[7]) << 24)
        let subsec = UInt16(inner[8]) | (UInt16(inner[9]) << 8)
        let bodyLen = Int(UInt16(inner[10]) | (UInt16(inner[11]) << 8))
        let bodyEnd = min(inner.count, 12 + bodyLen)
        let body = Array(inner[12..<bodyEnd])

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
            btAddress: btAddr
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

    init(
        rawBatteryTenths: Int?,
        batteryPercent: Double?,
        batteryMV: Int? = nil,
        isCharging: Bool?,
        wristStateRaw: UInt16?,
        contactState: WristContactState,
        conditionPagesBehind: Int? = nil,
        conditionWristStateRaw: UInt8? = nil
    ) {
        self.rawBatteryTenths = rawBatteryTenths
        self.batteryPercent = batteryPercent
        self.batteryMV = batteryMV
        self.isCharging = isCharging
        self.wristStateRaw = wristStateRaw
        self.contactState = contactState
        self.conditionPagesBehind = conditionPagesBehind
        self.conditionWristStateRaw = conditionWristStateRaw
    }

    static func decode(_ inner: [UInt8]) -> WhoopStatusPacket? {
        guard inner.count >= 12, inner[0] == 0x30 else { return nil }
        let eventID = UInt16(inner[2]) | (UInt16(inner[3]) << 8)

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
            let charging: Bool? = inner.count >= 22 ? (inner[21] != 0) : nil
            return WhoopStatusPacket(
                rawBatteryTenths: tenths,
                batteryPercent: batteryPct,
                batteryMV: mv,
                isCharging: charging,
                wristStateRaw: nil,
                contactState: .unknown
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
            let charging: Bool? = inner.count >= 22 ? (inner[21] != 0) : nil
            let wristCondRaw: UInt8? = inner.count >= 23 ? inner[22] : nil
            return WhoopStatusPacket(
                rawBatteryTenths: tenths,
                batteryPercent: batteryPct,
                batteryMV: nil,
                isCharging: charging,
                wristStateRaw: nil,
                contactState: .unknown,
                conditionPagesBehind: pagesBehind,
                conditionWristStateRaw: wristCondRaw
            )
        }
        return nil
    }
}


/// Bounded, connection-local transport diagnostics. Counts are observations,
/// not unique sensor records. No raw ECG, crash payload, or identifying data.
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

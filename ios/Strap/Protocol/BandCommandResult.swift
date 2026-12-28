import Foundation

/// Decoded WHOOP 5.0 / MG command response (`0x24` / `0x26`) from `FD4B0003`.
struct BandCommandResult: Equatable, Codable {
    let responseType: UInt8
    let responseSequence: UInt8
    let commandOpcode: UInt8
    let originSequence: UInt8
    let resultCode: UInt8
    let receivedAt: Date

    var isSuccess: Bool { resultCode == 0x01 }
    var isPending: Bool { resultCode == 0x02 }

    var commandName: String {
        switch commandOpcode {
        case 0x03: return "REALTIME_HR"
        case 0x0B: return "GET_CLOCK"
        case 0x0E: return "BROADCAST_HR"
        case 0x13: return "BUZZ"
        case 0x14: return "ABORT_HISTORICAL_TRANSMITS"
        case 0x16: return "SEND_HISTORICAL_DATA"
        case 0x17: return "HISTORICAL_DATA_ACK"
        case 0x1A: return "GET_BATTERY_LEVEL"
        case 0x1D: return "REBOOT_STRAP"
        case 0x22: return "GET_DATA_RANGE"
        case 0x42: return "SET_ALARM"
        case 0x43: return "GET_ALARM_TIME"
        case 0x44: return "RUN_ALARM"
        case 0x45: return "DISABLE_ALARM"
        case 0x51: return "START_RAW_DATA"
        case 0x52: return "STOP_RAW_DATA"
        case 0x54: return "GET_BODY_LOCATION_AND_STATUS"
        case 0x6A: return "SET_IMU_STREAM"
        case 0x91: return "CLIENT_HELLO"
        case 0x93: return "GET_CLOCK_GEN5"
        case 0x97: return "GET_BATTERY_PACK_INFO"
        default: return String(format: "CMD_0x%02X", commandOpcode)
        }
    }

    static func decode(_ inner: [UInt8], now: Date = Date()) -> BandCommandResult? {
        guard inner.count >= 5, inner[0] == 0x24 || inner[0] == 0x26 else { return nil }
        return BandCommandResult(
            responseType: inner[0],
            responseSequence: inner[1],
            commandOpcode: inner[2],
            originSequence: inner[3],
            resultCode: inner[4],
            receivedAt: now
        )
    }
}

/// Decoded Gen5 `GET_CLOCK` (`0x0B`) or `GET_CLOCK_GEN5` (`0x93`) command response.
/// Distinguishes physical `0x0B` capture evidence (`dec05_history_peek.jsonl`:
/// `24 <seq> 0B <origin> 01 <unix u32 LE> <subsec u16 LE> ...`) from synthetic/public
/// `0x93` fixtures.
struct Gen5ClockResponse: Equatable {
    enum EvidenceSource: String, Equatable {
        case physicalCapture0x0B
        case syntheticOrPublic0x93
    }

    let opcode: UInt8
    let strapUnix: UInt32
    let subsecQ15: UInt16?
    let evidenceSource: EvidenceSource

    static func decodeFromCommandResponse(_ inner: [UInt8]) -> Gen5ClockResponse? {
        guard inner.count >= 9,
              inner[0] == 0x24 || inner[0] == 0x26,
              inner[4] == 0x01 else { return nil }
        func u16(_ off: Int) -> UInt16 {
            UInt16(inner[off]) | (UInt16(inner[off + 1]) << 8)
        }
        func u32(_ off: Int) -> UInt32 {
            UInt32(inner[off])
                | (UInt32(inner[off + 1]) << 8)
                | (UInt32(inner[off + 2]) << 16)
                | (UInt32(inner[off + 3]) << 24)
        }
        let op = inner[2]
        if op == 0x0B {
            let unix = u32(5)
            guard unix >= 1_700_000_000 else { return nil }
            let subsec = inner.count >= 11 ? u16(9) : nil
            return Gen5ClockResponse(opcode: op, strapUnix: unix, subsecQ15: subsec, evidenceSource: .physicalCapture0x0B)
        }
        if op == 0x93, inner.count >= 10, inner[5] == 0x01 {
            let unix = u32(6)
            guard unix >= 1_700_000_000 else { return nil }
            let subsec = inner.count >= 12 ? u16(10) : nil
            return Gen5ClockResponse(opcode: op, strapUnix: unix, subsecQ15: subsec, evidenceSource: .syntheticOrPublic0x93)
        }
        return nil
    }
}

/// Decoded 104-byte revision-1 body of a successful Gen5 `CLIENT_HELLO (0x91)` response.
/// Body starts at `inner[5]` (after the 5-byte `0x24/0x26` command-response header).
struct Gen5HelloInfo: Equatable {
    static let semanticBodyLength = 104

    let helloRevision: UInt8
    let batteryPercent: Double?
    let isCharging: Bool
    let tsSeconds: UInt32
    let tsSubseconds: UInt32
    let serial: String
    let hardwareFamily: UInt32
    let pcbaRevision: UInt32
    let opticalDiscriminator: UInt32
    let firmwareMajor: UInt8
    let firmwareMinor: UInt8
    let firmwareBuild: UInt8
    let firmwareUnreleased: UInt32
    let sigprocMajor: UInt8
    let sigprocMinor: UInt8
    let sigprocPatch: UInt8
    let hrBroadcast: Bool
    let wristOn: Bool?
    let errorByte: Int8
    let lockFlags: UInt8?
    let certCounterSeconds: UInt32?

    init(
        helloRevision: UInt8,
        batteryPercent: Double?,
        isCharging: Bool,
        tsSeconds: UInt32,
        tsSubseconds: UInt32,
        serial: String,
        hardwareFamily: UInt32,
        pcbaRevision: UInt32,
        opticalDiscriminator: UInt32,
        firmwareMajor: UInt8,
        firmwareMinor: UInt8,
        firmwareBuild: UInt8,
        firmwareUnreleased: UInt32,
        sigprocMajor: UInt8,
        sigprocMinor: UInt8,
        sigprocPatch: UInt8,
        hrBroadcast: Bool,
        wristOn: Bool?,
        errorByte: Int8,
        lockFlags: UInt8? = nil,
        certCounterSeconds: UInt32? = nil
    ) {
        self.helloRevision = helloRevision
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.tsSeconds = tsSeconds
        self.tsSubseconds = tsSubseconds
        self.serial = serial
        self.hardwareFamily = hardwareFamily
        self.pcbaRevision = pcbaRevision
        self.opticalDiscriminator = opticalDiscriminator
        self.firmwareMajor = firmwareMajor
        self.firmwareMinor = firmwareMinor
        self.firmwareBuild = firmwareBuild
        self.firmwareUnreleased = firmwareUnreleased
        self.sigprocMajor = sigprocMajor
        self.sigprocMinor = sigprocMinor
        self.sigprocPatch = sigprocPatch
        self.hrBroadcast = hrBroadcast
        self.wristOn = wristOn
        self.errorByte = errorByte
        self.lockFlags = lockFlags
        self.certCounterSeconds = certCounterSeconds
    }

    /// Returns revision-3 lock status when initialized, or `nil` for revision 1
    /// or when bit `0x80` reports uninitialized/timed-out lock state.
    var isDataLocked: Bool? {
        guard helloRevision == 3, let lockFlags, (lockFlags & 0x80) == 0 else { return nil }
        return (lockFlags & 0x40) != 0
    }

    var firmwareVersion: String {
        "\(firmwareMajor).\(firmwareMinor).\(firmwareBuild).\(firmwareUnreleased)"
    }

    var sigprocVersion: String {
        "\(sigprocMajor).\(sigprocMinor).\(sigprocPatch)"
    }

    /// Optical discriminator `[0, 38)` identifies WHOOP MG (Maverick) in revision-1 HELLO.
    var isMaverick: Bool {
        helloRevision == 1 && opticalDiscriminator < 38
    }

    /// Optical discriminator `[48, 86)` identifies standard WHOOP 5.0 (Goose).
    var isWhoop5: Bool {
        (48..<86).contains(opticalDiscriminator)
    }

    /// Decode from the full `0x24`/`0x26` command-response `inner` payload (`>= 109` bytes).
    static func decodeFromCommandResponse(_ inner: [UInt8]) -> Gen5HelloInfo? {
        guard inner.count >= 5 + semanticBodyLength,
              inner[0] == 0x24 || inner[0] == 0x26,
              inner[2] == 0x91,
              inner[4] == 0x01 else { return nil }
        return decode(body: Array(inner.dropFirst(5)))
    }

    /// Decode from the response body starting right after the 5-byte command-response header.
    static func decode(body: [UInt8]) -> Gen5HelloInfo? {
        guard body.count >= semanticBodyLength, body[0] == 1 || body[0] == 3 else { return nil }
        if body[0] == 3, body.count < 111 { return nil }
        func u32(_ off: Int) -> UInt32 {
            UInt32(body[off])
                | (UInt32(body[off + 1]) << 8)
                | (UInt32(body[off + 2]) << 16)
                | (UInt32(body[off + 3]) << 24)
        }
        func cstr(_ start: Int, _ end: Int) -> String {
            var bytes: [UInt8] = []
            for i in start..<min(end, body.count) {
                let c = body[i]
                if c == 0 { break }
                guard c >= 0x20 && c < 0x7F else { return "" }
                bytes.append(c)
            }
            return String(bytes: bytes, encoding: .ascii) ?? ""
        }

        let rawBatteryTenths = u32(1)
        let batteryPct: Double? = rawBatteryTenths <= 1000
            ? (Double(rawBatteryTenths) / 10.0 * 10.0).rounded() / 10.0
            : nil

        return Gen5HelloInfo(
            helloRevision: body[0],
            batteryPercent: batteryPct,
            isCharging: (body[5] & 0x01) != 0,
            tsSeconds: u32(6),
            tsSubseconds: u32(10),
            serial: cstr(14, 25),
            hardwareFamily: u32(79),
            pcbaRevision: u32(83),
            opticalDiscriminator: u32(87),
            firmwareMajor: body[91],
            firmwareMinor: body[92],
            firmwareBuild: body[93],
            firmwareUnreleased: u32(94),
            sigprocMajor: body[98],
            sigprocMinor: body[99],
            sigprocPatch: body[100],
            hrBroadcast: body[101] != 0,
            wristOn: body[102] == 1 ? true : (body[102] == 0 ? false : nil),
            errorByte: Int8(bitPattern: body[103]),
            lockFlags: body[0] == 3 ? body[103] : nil,
            certCounterSeconds: body[0] == 3 ? u32(107) : nil
        )
    }
}

/// Candidate alarm response layout for offline fixture decoding only.
/// The request opcode and firmware contract remain unverified; this parser does not
/// authorize transmission or establish physical alarm confirmation.
struct Gen5AlarmTimeResponse: Equatable {
    private static let candidateResponseOpcode: UInt8 = 0x43
    let revision: UInt8
    let isArmed: Bool
    let epochSeconds: Int?

    static func decodeFromCommandResponse(_ inner: [UInt8]) -> Gen5AlarmTimeResponse? {
        guard inner.count >= 6,
              inner[0] == 0x24 || inner[0] == 0x26,
              inner[2] == candidateResponseOpcode,
              inner[4] == 0x01 else { return nil }
        let body = Array(inner.dropFirst(5))
        guard let rev = body.first else { return nil }
        // Supported forms: rev 4 `[rev=4, alarmID, enabled(0/1), u32 epoch...]` or
        // compact `[rev=1, enabled(0/1), (optional u32 epoch)]`.
        if body.count >= 7, body[2] <= 1 {
            let epochRaw = UInt32(body[3])
                | (UInt32(body[4]) << 8)
                | (UInt32(body[5]) << 16)
                | (UInt32(body[6]) << 24)
            let armed = body[2] == 1
            let epoch: Int? = (armed && epochRaw >= 1_600_000_000) ? Int(epochRaw) : nil
            return Gen5AlarmTimeResponse(revision: rev, isArmed: armed && epoch != nil, epochSeconds: epoch)
        }
        if body.count >= 2, body[1] <= 1 {
            let armed = body[1] == 1
            if body.count >= 6 {
                let epochRaw = UInt32(body[2])
                    | (UInt32(body[3]) << 8)
                    | (UInt32(body[4]) << 16)
                    | (UInt32(body[5]) << 24)
                let epoch: Int? = (armed && epochRaw >= 1_600_000_000) ? Int(epochRaw) : nil
                return Gen5AlarmTimeResponse(revision: rev, isArmed: armed && epoch != nil, epochSeconds: epoch)
            }
            return Gen5AlarmTimeResponse(revision: rev, isArmed: armed, epochSeconds: nil)
        }
        return nil
    }
}


/// Decoded Gen5 `GET_BODY_LOCATION_AND_STATUS` (`0x54`) reply body.
/// Matches Python `decode_command_response`: preserves `locationRaw` while
/// gating `onBody` to revision 1 and boolean byte values (`0` or `1`).
struct Gen5BodyLocationResponse: Equatable {
    let revision: UInt8
    let locationRaw: UInt8

    var isRevisionSupported: Bool { revision == 1 }
    var onBody: Bool? {
        guard revision == 1, locationRaw == 0 || locationRaw == 1 else { return nil }
        return locationRaw == 1
    }

    static func decode(body: [UInt8]) -> Gen5BodyLocationResponse? {
        guard body.count >= 4 else { return nil }
        return Gen5BodyLocationResponse(revision: body[0], locationRaw: body[3])
    }
}

/// Decoded Gen5 `GET_BATTERY_PACK_INFO` (`0x97`) reply body (`>= 28` bytes).
/// `chargeRaw` at `body[24..<26]` matches `whoop-rs@5cd06bc2` and `eid=109`
/// field width; pending a live `0x97` wire capture for final unit confirmation.
struct Gen5BatteryPackInfoResponse: Equatable {
    let revision: UInt8
    let attached: Bool?
    let chargeRaw: UInt16
    let packTypeRaw: UInt8
    let statusRaw: UInt8
    let statusKnown: Bool

    static func decode(body: [UInt8]) -> Gen5BatteryPackInfoResponse? {
        guard body.count >= 28, body[0] == 1 else { return nil }
        let charge = UInt16(body[24]) | (UInt16(body[25]) << 8)
        let attached: Bool? = body[1] == 1 ? true : (body[1] == 0 ? false : nil)
        return Gen5BatteryPackInfoResponse(
            revision: body[0],
            attached: attached,
            chargeRaw: charge,
            packTypeRaw: body[26],
            statusRaw: body[27],
            statusKnown: body[27] <= 1
        )
    }
}

/// Offline WHOOP 5.81.0 reflection candidate: PacketType table 0x109509378
/// maps realtime steps to 0x29, metadata events to 0x31 (Phase 5 report).
/// No live hardware fixture yet. Do NOT transmit a toggle, update wear,
/// or add these counts to daily steps.
/// Only use for a separately identified offline steps payload.
struct RealtimeStepsResearchPacket: Equatable {
    let sequence: UInt32
    let epoch: UInt32
    let subsecondQ15: UInt16
    let stepCount: UInt16
    let bodyStatusRaw: UInt8
    let reserved1: UInt32
    let reserved2: UInt32
    var timestamp: Double { Double(epoch) + Double(subsecondQ15) / 32768 }
    var onBodyCandidate: Bool { (bodyStatusRaw & 1) != 0 }

    static func decodeOffline(_ b: [UInt8]) -> Self? {
        guard b.count == 23 || b.count == 24 else { return nil }
        guard b[0] == 0x29, b[1] == 1, b.dropFirst(23).allSatisfy({ $0 == 0 }) else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
        let sub = u16(10)
        guard sub < 32768 else { return nil }
        return Self(sequence: u32(2), epoch: u32(6), subsecondQ15: sub,
                    stepCount: u16(12), bodyStatusRaw: b[14],
                    reserved1: u32(15), reserved2: u32(19))
    }
}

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

    var commandName: String {
        switch commandOpcode {
        case 0x03: return "REALTIME_HR"
        case 0x0B: return "GET_CLOCK"
        case 0x0E: return "BROADCAST_HR"
        case 0x13: return "BUZZ"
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
    let wristOn: Bool
    let errorByte: Int8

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
        guard body.count >= semanticBodyLength else { return nil }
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
            wristOn: body[102] == 1,
            errorByte: Int8(bitPattern: body[103])
        )
    }
}

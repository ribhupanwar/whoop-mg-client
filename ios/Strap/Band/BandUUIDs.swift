import CoreBluetooth

/// Gen5 GATT identifiers and standard Bluetooth SIG services.
enum BandUUID {
    static let service = CBUUID(string: "fd4b0001-cce1-4033-93ce-002d5875f58a")
    static let commandTo = CBUUID(string: "fd4b0002-cce1-4033-93ce-002d5875f58a")
    static let commandFrom = CBUUID(string: "fd4b0003-cce1-4033-93ce-002d5875f58a")
    static let events = CBUUID(string: "fd4b0004-cce1-4033-93ce-002d5875f58a")
    static let data = CBUUID(string: "fd4b0005-cce1-4033-93ce-002d5875f58a")
    static let memfault = CBUUID(string: "fd4b0007-cce1-4033-93ce-002d5875f58a")
    // Discovery only: no subscription, read or command for unknown roles.
    static let research08 = CBUUID(string: "fd4b0008-cce1-4033-93ce-002d5875f58a")
    static let research09 = CBUUID(string: "fd4b0009-cce1-4033-93ce-002d5875f58a")

    // Standard Bluetooth SIG Heart Rate Service (0x180D)
    static let heartRateService     = CBUUID(string: "180D")
    static let heartRateMeasurement = CBUUID(string: "2A37")

    // Standard Bluetooth SIG Device Information Service (0x180A)
    static let deviceInfoService    = CBUUID(string: "180A")
    static let modelNumber          = CBUUID(string: "2A24")
    static let serialNumber         = CBUUID(string: "2A25")
    static let firmwareRevision     = CBUUID(string: "2A26")
    static let hardwareRevision     = CBUUID(string: "2A27")
    static let softwareRevision     = CBUUID(string: "2A28")
    static let manufacturerName     = CBUUID(string: "2A29")

    // Standard Battery Service (0x180F)
    static let batteryService       = CBUUID(string: "180F")
    static let batteryLevel         = CBUUID(string: "2A19")

    static let notifiable: [CBUUID] = [commandFrom, events, data, memfault]

    static let disCharacteristics: [CBUUID] = [
        modelNumber,
        serialNumber,
        firmwareRevision,
        hardwareRevision,
        softwareRevision,
        manufacturerName
    ]
}

/// Command opcodes observed on gen5 hardware.
/// FORGET_BONDS (0x0F), FORCE_TRIM (0x19), and POWER_CYCLE_STRAP (0x20) are
/// destructive/quarantined.
/// REBOOT_STRAP (0x1D / 29) is the verified warm MCU reboot that preserves flash history.
///
/// WHOOP 4-only opcodes — NOT USABLE FOR WHOOP 5.0/MG (silently no-op or unsupported on Gen5):
/// - `0x02` (`GET_MAX_PROTOCOL_VERSION`)
/// - `0x07` (`REPORT_VERSION_INFO`)
/// - `0x23` (`GET_HELLO_HARVARD`)
enum BandCommand: UInt8 {
    case realtimeHROn = 0x03
    case getClock = 0x0B
    case setGenericHRProfile = 0x0E
    case abortHistoricalTransmits = 0x14
    case sendHistoricalData = 0x16
    case historicalDataResult = 0x17
    case forceTrim = 0x19              // 25: Quarantined destructive flash trim
    case rebootStrap = 0x1D            // 29: Verified warm MCU reboot
    case powerCycleStrap = 0x20        // 32: Quarantined cold power cycle
    case getDataRange = 0x22
    case getAlarmTime = 0x43 // Verified GET_ALARM_TIME readback
    case startRawData = 0x51           // 81: volatile raw-producer enable (must precede 0x6A [1,1] on WHOOP 5/MG)
    case stopRawData = 0x52            // 82: volatile raw-producer disable (paired with 0x6A [1,0])
    case setIMUStream = 0x6A           // 106: TOGGLE_IMU_MODE (Gen5 selector: [0x01, 0x01/0x00])
    case clientHello = 0x91
    case getClockGen5 = 0x93
}

/// Hardware event notification codes notified asynchronously on fd4b0004.
enum BandHardwareEvent: UInt8 {
    case chargingOn = 0x07                 // 7: Charger / battery pack charging active
    case chargingOff = 0x08                // 8: Charger / battery pack charging stopped
    case wristOn = 0x09                    // 9: Optical PPG / capacitive on-wrist (green LEDs on)
    case wristOff = 0x0A                   // 10: Optical PPG off-wrist (green LEDs off)
    case bleConnectionUp = 0x0B            // 11: BLE connected
    case bleConnectionDown = 0x0C          // 12: BLE disconnected
    case rtcLost = 0x0D                    // 13: RTC desynchronized
    case doubleTap = 0x0E                  // 14: Accelerometer double-tap detected
    case boot = 0x0F                       // 15: Power-on / reboot
    case setRTC = 0x10                     // 16: Time synchronized
    case pairingMode = 0x12                // 18: Pairing mode activated (pulsing blue LED)
    case batteryPackConnected = 0x15       // 21: Charger attached
    case batteryPackRemoved = 0x16         // 22: Charger detached
    case flashInitComplete = 0x1C          // 28: Flash init complete
    case strapConditionReport = 0x1D       // 29: Live backlog / battery / wear condition
    case bleBonded = 0x1F                  // 31: BLE pairing/bonding completed (Gen5; not 23)
    case bleRealtimeHROn = 0x21            // 33: Realtime HR stream enabled
    case bleRealtimeHROff = 0x22           // 34: Realtime HR stream disabled
    // WHOOP 5.83.0 binary-reported event IDs; passive framed diagnostics only.
    case afeReset = 0x24
    case ch1SaturationDetected = 0x28
    case ch2SaturationDetected = 0x29
    case accelerometerSaturationDetected = 0x2A
    case bleHRProfileEnable = 0x18         // 24: Standard 0x180D HR broadcast active
    case hapticsFired = 0x3C               // 60: Haptics pattern fired
    case bootDeviceInfo = 0x3D             // 61: Boot firmware/sigproc identity (rev 2, 40B)
    case bootCounter = 0x3E                // 62: Persistent boot counter (rev 2, 28B)
    case extendedBatteryInformation = 0x3F // 63: Extended battery telemetry (rev 3, 12B)
    case hapticsTerminated = 0x64          // 100: Haptics pattern terminated
    case batteryPackInfo = 0x6D            // 109: Puffin battery pack info event
    case chargerStatusReport = 0x6E        // 110: Periodic charger status report (rev 1, 8B)
    case temperatureLevel = 0x6F           // 111: Skin temperature level update (Gen5; not 17)
    case rebootReason = 0x70               // 112: Pre-reboot reason code (rev 1, 20B)
    case chargerStatusChanged = 0x75       // 117: Charger state transition (rev 1, 4B)
    case wearDetectState = 0x78            // 120: Wear-detection state transition (rev 1, 32B)
    case genericFirmwareEvent = 0x7B       // 123: Generic firmware event (u16 sub-id at body[1])
    case genericFirmwareEvent0x7C = 0x7C // 124: Generic firmware event 0x7C (opaque; do not assign semantic meaning)

    var sensorIntegrityDiagnostic: String? {
        switch self {
        case .afeReset: return "afe_reset"
        case .ch1SaturationDetected: return "ch1_saturation"
        case .ch2SaturationDetected: return "ch2_saturation"
        case .accelerometerSaturationDetected: return "accelerometer_saturation"
        default: return nil
        }
    }
}

enum BandPacket {
    static let command: UInt8 = 0x23
    static let commandResponse: UInt8 = 0x24
    static let puffinCommandResponse: UInt8 = 0x26
    static let realtimeData: UInt8 = 0x28
    static let realtimeRawData: UInt8 = 0x2B
    static let historicalData: UInt8 = 0x2F
    static let hardwareEvent: UInt8 = 0x30
    static let metadata: UInt8 = 0x31
    static let consoleLog: UInt8 = 0x32
    static let realtimeImuStream: UInt8 = 0x33
    static let historicalImuStream: UInt8 = 0x34
    static let puffinEventsFromStrap: UInt8 = 0x36
    static let historyStart: UInt8 = 0x01
    static let historyEnd: UInt8 = 0x02
}

import Foundation

/// Observations from the existing GATT/HELLO callbacks. The BLE state machine
/// continues to use BandStatus and its existing readiness gates.
enum BandDeviceSetupPhase: Equatable {
    case discoveringServices
    case preparingNotifications
    case authenticating
    case awaitingSystemPairing
}

enum BandBluetoothAvailability: Equatable {
    case available
    case poweredOff
    case permissionDenied
    case unsupported
    case initializing
}

enum BandConnectionPresentation: Equatable {
    case unpaired, disconnected, scanning, connecting, discoveringServices
    case preparingNotifications, authenticating, awaitingSystemPairing
    case ready, synchronizing, reconnecting
    case bluetoothOff, permissionDenied, unavailable, bluetoothStarting
    case failed(String)

    init(status: BandStatus, bluetooth: BandBluetoothAvailability, setup: BandDeviceSetupPhase?,
         linkConnected: Bool, handshakeConfirmed: Bool, syncActive: Bool, hasSavedBand: Bool) {
        switch bluetooth {
        case .poweredOff:
            self = .bluetoothOff
            return
        case .permissionDenied:
            self = .permissionDenied
            return
        case .unsupported:
            self = .unavailable
            return
        case .initializing:
            self = .bluetoothStarting
            return
        case .available: break
        }
        if case .failed(let message) = status {
            self = .failed(message)
        } else if linkConnected && handshakeConfirmed {
            self = syncActive ? .synchronizing : .ready
        } else if linkConnected {
            switch setup {
            case .discoveringServices: self = .discoveringServices
            case .authenticating: self = .authenticating
            case .awaitingSystemPairing: self = .awaitingSystemPairing
            case .preparingNotifications, nil: self = .preparingNotifications
            }
        } else {
            switch status {
            case .reconnecting: self = .reconnecting
            case .scanning, .deviceFound: self = .scanning
            case .connecting: self = .connecting
            default: self = hasSavedBand ? .disconnected : .unpaired
            }
        }
    }

    var title: String {
        switch self {
        case .unpaired: return "No saved band"
        case .disconnected: return "Disconnected"
        case .scanning: return "Searching nearby"
        case .connecting: return "Connecting"
        case .discoveringServices: return "Discovering services"
        case .preparingNotifications: return "Preparing band connection"
        case .authenticating: return "Authenticating"
        case .awaitingSystemPairing: return "Waiting for Bluetooth pairing"
        case .ready: return "Connected"
        case .synchronizing: return "Synchronizing"
        case .reconnecting: return "Reconnecting"
        case .bluetoothOff: return "Bluetooth is off"
        case .permissionDenied: return "Bluetooth permission denied"
        case .unavailable: return "Bluetooth unavailable"
        case .bluetoothStarting: return "Waiting for Bluetooth"
        case .failed: return "Connection failed"
        }
    }

    var detail: String? {
        switch self {
        case .unpaired: return "Pair your band to sync its history with STRAP."
        case .disconnected, .reconnecting: return "Keep your saved band near this iPhone."
        case .discoveringServices: return "Bluetooth is connected. STRAP is looking for the band’s services."
        case .preparingNotifications: return "STRAP is preparing the services required to exchange data."
        case .authenticating: return "Waiting for the band to acknowledge the connection."
        case .awaitingSystemPairing: return "If iOS shows a pairing prompt, tap Pair to continue."
        case .bluetoothOff: return "Turn on Bluetooth in iPhone Settings, then try again."
        case .permissionDenied: return "Allow STRAP to use Bluetooth in iPhone Settings."
        case .unavailable: return "This device can’t connect to a Bluetooth Low Energy band."
        case .bluetoothStarting: return "STRAP will be able to search once Bluetooth is available."
        case .failed(let message): return message
        default: return nil
        }
    }

    var isReady: Bool { self == .ready || self == .synchronizing }

    var inProgress: Bool {
        switch self {
        case .scanning, .connecting, .discoveringServices, .preparingNotifications,
             .authenticating, .awaitingSystemPairing, .reconnecting, .synchronizing, .bluetoothStarting:
            return true
        default:
            return false
        }
    }
}

struct BandBatteryPresentation: Equatable {
    // A UI aging threshold only. Battery read cadence and protocol decisions
    // stay with BandLink.
    static let currentInterval: TimeInterval = 30 * 60
    static let lowThreshold = 20

    let percent: Int?
    let observedAt: Date?
    let currentUntil: Date?
    let isCurrent: Bool
    /// Nil when the caller does not know the source; text is then unchanged.
    let origin: BandBatteryOrigin?
    /// For a saved reading, the source that originally reported it.
    let reportedBy: BandBatteryOrigin?

    init(percent: Int?, currentLinkObservedAt: Date?, cachedObservedAt: Date?, connected: Bool, now: Date,
         origin: BandBatteryOrigin? = nil, reportedBy: BandBatteryOrigin? = nil) {
        self.percent = percent
        self.origin = percent == nil ? nil : origin
        self.reportedBy = percent == nil ? nil : reportedBy
        observedAt = percent == nil ? nil : currentLinkObservedAt ?? cachedObservedAt
        currentUntil = percent != nil && connected
            ? currentLinkObservedAt?.addingTimeInterval(Self.currentInterval) : nil
        isCurrent = currentUntil.map { expires in
            now >= expires.addingTimeInterval(-Self.currentInterval) && now < expires
        } ?? false
    }

    var isLow: Bool { isCurrent && percent.map { $0 < Self.lowThreshold } == true }

    var compactText: String {
        guard let percent else { return "—" }
        return isCurrent ? "\(percent)%" : "\(percent)% last"
    }

    var accessibilityText: String {
        guard let percent else { return "Battery level unavailable" }
        let base = isCurrent ? "Battery \(percent) percent" : "Last battery reading \(percent) percent"
        guard let sourceText else { return base }
        return "\(base), \(sourceText)"
    }

    /// Where the value came from. Nil when the source is unknown or the reading is
    /// a current vendor reading, which needs no qualification.
    var sourceText: String? {
        guard percent != nil, let origin else { return nil }
        switch origin {
        case .vendorTelemetry:
            return isCurrent ? nil : origin.label
        case .standardGATT:
            return origin.label
        case .cached:
            return reportedBy.map { "saved reading from \($0.label)" } ?? origin.label
        }
    }

    /// Settings/firmware row text. Identical to the previous wording whenever the
    /// source is unknown; the genuine observation time is only ever the reading's own.
    var settingsText: String {
        guard let percent else { return "Unavailable" }
        guard origin != nil else { return isCurrent ? "\(percent)%" : "\(percent)% · last reported" }
        var parts = ["\(percent)%"]
        if !isCurrent {
            if let observedAt {
                parts.append("last reported \(observedAt.formatted(date: .abbreviated, time: .shortened))")
            } else {
                parts.append("last reported")
            }
        }
        if let sourceText { parts.append(sourceText) }
        return parts.joined(separator: " · ")
    }
}

/// Wires the persisted telemetry stores (firmware change notice, last battery
/// reading) to the band link once. Every battery presentation read calls this, so
/// it is in place from the first screen render, before the band connects.
enum BandTelemetryPersistence {
    private static weak var attachedBand: BandLink?

    static func start(for band: BandLink) {
        guard Thread.isMainThread, attachedBand !== band else { return }
        attachedBand = band
        FirmwareChangeNoticeStore.shared.attach(to: band)
        BandBatteryReadingCache.shared.attach(to: band)
    }
}

extension BandLink {
    var connectionPresentation: BandConnectionPresentation {
        BandConnectionPresentation(
            status: status, bluetooth: bluetoothAvailability, setup: deviceSetupPhase,
            linkConnected: isConnected, handshakeConfirmed: hrBondConfirmed,
            syncActive: status == .draining || isSavingHistory || isAnalyzingHistory,
            hasSavedBand: preferredBandID != nil
        )
    }

    var batteryPresentation: BandBatteryPresentation { batteryPresentation(at: Date()) }

    func batteryPresentation(at now: Date) -> BandBatteryPresentation {
        BandTelemetryPersistence.start(for: self)
        return BandBatteryPresentationResolver.resolve(
            livePercent: batteryPercent, liveObservedAt: batteryObservedAt, liveSource: batterySource,
            cached: BandBatteryReadingCache.shared.lastReading(for: preferredBandID),
            hasBand: preferredBandID != nil || isConnected, connected: isConnected, now: now)
    }

    var chargingPresentation: Bool? {
        isConnected ? observedChargingState : nil
    }
}

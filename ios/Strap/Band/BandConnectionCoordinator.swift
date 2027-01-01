import CoreBluetooth
import Foundation

/// Explicit typed disconnection / failure reasons so UI and automatic recovery
/// never conflate transient RF drops with removed OS bonds or radio off states.
enum BandDisconnectionReason: Equatable {
    case explicitDisconnect
    case unpaired
    case bluetoothPoweredOff
    case bluetoothUnauthorized
    case bluetoothUnsupported
    case restorationBadCentralState
    case restorationConnectingTimedOut
    case peripheralDisconnected(code: Int?, domain: String?)
    case connectFailed(code: Int?)
    case serviceDiscoveryFailed(String)
    case characteristicDiscoveryFailed(String)
    case notificationSubscriptionFailed(String)
    case helloTimedOut(statusCode: UInt8?)
    case commandWriteTimedOut(opcode: UInt8)
    case authenticationLost
    case pairingInformationRemoved
    case strapRebootExpected
    case historyCapacityExceeded(String)
    case historyAckExhausted
    case unknown(String)

    var preservesPairing: Bool {
        switch self {
        case .unpaired:
            return false
        default:
            return true
        }
    }

    var shortDescription: String {
        switch self {
        case .explicitDisconnect: return "Disconnected by user"
        case .unpaired: return "Band unpaired"
        case .bluetoothPoweredOff: return "Bluetooth is off"
        case .bluetoothUnauthorized: return "Bluetooth permission denied"
        case .bluetoothUnsupported: return "Bluetooth LE unsupported"
        case .restorationBadCentralState: return "Bluetooth unavailable during background restoration"
        case .restorationConnectingTimedOut: return "Restored connection timed out"
        case .peripheralDisconnected(let code, _):
            return code.map { "Peripheral disconnected (code \($0))" } ?? "Peripheral disconnected"
        case .connectFailed(let code):
            return code.map { "Connection failed (code \($0))" } ?? "Connection failed"
        case .serviceDiscoveryFailed(let msg): return "Service discovery failed: \(msg)"
        case .characteristicDiscoveryFailed(let msg): return "Characteristic discovery failed: \(msg)"
        case .notificationSubscriptionFailed(let msg): return "Notification subscription failed: \(msg)"
        case .helloTimedOut(let code):
            return code.map { String(format: "CLIENT_HELLO failed (0x%02X)", $0) } ?? "Handshake timed out"
        case .commandWriteTimedOut(let opcode):
            return String(format: "Command 0x%02X write timed out", opcode)
        case .authenticationLost: return "Authentication rejected or expired"
        case .pairingInformationRemoved: return "iOS Bluetooth pairing was removed"
        case .strapRebootExpected: return "WHOOP strap is rebooting"
        case .historyCapacityExceeded(let budget): return "History buffer limit reached (\(budget))"
        case .historyAckExhausted: return "History acknowledgement retries exhausted"
        case .unknown(let msg): return msg
        }
    }
}

/// Explicit typed BLE transport lifecycle state independent of historical sync or metrics.
enum BandTransportLifecycleState: Equatable {
    case unpaired
    case disconnected(BandDisconnectionReason?)
    case bluetoothUnavailable(BandBluetoothAvailability)
    case restoring(peripheralID: UUID, awaitingPowerOn: Bool)
    case searching
    case connecting(attempt: Int)
    case discoveringServices
    case discoveringCharacteristics
    case subscribingNotifications(remaining: Int)
    case authenticating
    case awaitingSystemPairing
    case ready
    case reconnecting(attempt: Int, reason: BandDisconnectionReason)
    case failed(BandDisconnectionReason)

    var isProtocolReady: Bool {
        self == .ready
    }

    var isLinkActive: Bool {
        switch self {
        case .discoveringServices, .discoveringCharacteristics,
             .subscribingNotifications, .authenticating, .awaitingSystemPairing, .ready:
            return true
        default:
            return false
        }
    }
}

/// Priority lanes for GATT writes. Never preempts an already in-flight write,
/// preserving durable `historicalDataResult` (`0x17`) ACKs intact.
enum BandCommandPriority: Int, Comparable {
    case low = 0
    case normal = 1
    case high = 2
    case handshake = 3
    case criticalAck = 4

    static func < (lhs: BandCommandPriority, rhs: BandCommandPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    static func `default`(for opcode: UInt8) -> BandCommandPriority {
        switch opcode {
        case BandCommand.historicalDataResult.rawValue,
             BandCommand.abortHistoricalTransmits.rawValue:
            return .criticalAck
        case BandCommand.clientHello.rawValue:
            return .handshake
        case BandCommand.getDataRange.rawValue,
             BandCommand.getClock.rawValue,
             BandCommand.getClockGen5.rawValue,
             BandCommand.sendHistoricalData.rawValue,
             BandCommand.startRawData.rawValue,
             BandCommand.stopRawData.rawValue,
             BandCommand.setIMUStream.rawValue:
            return .high
        case BandCommand.realtimeHROn.rawValue,
             BandHaptics.alarmOpcode,
             BandHaptics.disableOpcode,
             BandHaptics.buzzOpcode,
             BandCommand.rebootStrap.rawValue:
            return .normal
        case BandCommand.setGenericHRProfile.rawValue:
            return .low
        default:
            return .normal
        }
    }
}

/// Insertion helper preserving element 0 whenever `inFlight == true` so active
/// ATT writes (especially committed `0x17` ACKs) are never displaced mid-write.
/// Also applies bounded starvation protection after `maxConsecutiveHighDispatches`
/// high-priority commands so low-priority requests are not starved indefinitely.
enum BandCommandQueueScheduler {
    static let maxConsecutiveHighDispatches = 8

    static func insertionIndex<T>(
        in queue: [T],
        inFlight: Bool,
        priority: BandCommandPriority,
        consecutiveHighDispatches: Int = 0,
        priorityOf: (T) -> BandCommandPriority
    ) -> Int {
        let start = inFlight && !queue.isEmpty ? 1 : 0
        // Protect low-priority commands from indefinite starvation unless this
        // incoming command is a critical durable ACK / abort.
        if priority < .criticalAck && priority > .low && consecutiveHighDispatches >= maxConsecutiveHighDispatches {
            return queue.count
        }
        var index = start
        while index < queue.count {
            if priority > priorityOf(queue[index]) {
                return index
            }
            index += 1
        }
        return queue.count
    }
}

/// Monotonic generation guard rejecting stale CoreBluetooth & Dispatch callbacks
/// from closed or superseded peripheral links.
struct BandConnectionGenerationGate: Equatable {
    private(set) var generation: UInt64 = 1
    private(set) var staleCallbackRejections: Int = 0

    @discardableResult
    mutating func advance() -> UInt64 {
        generation &+= 1
        return generation
    }

    mutating func accept(callbackGeneration: UInt64, peripheralMatches: Bool = true) -> Bool {
        guard peripheralMatches, callbackGeneration == generation else {
            staleCallbackRejections += 1
            return false
        }
        return true
    }

    mutating func rejectStalePeripheral() {
        staleCallbackRejections += 1
    }
}

/// Strict GATT service, characteristic, and notification readiness gate.
/// Connection never advances to `.ready` until essential service characteristics
/// are discovered and required notification subscriptions confirm active.
struct BandDiscoverySubscriptionGate: Equatable {
    private(set) var hasDiscoveredPrimaryService = false
    private(set) var hasCommandWriteCharacteristic = false
    private(set) var discoveredNotifiable: Set<CBUUID> = []
    private(set) var subscribedNotifiable: Set<CBUUID> = []
    private(set) var optionalMemfaultFailed = false

    mutating func reset() {
        hasDiscoveredPrimaryService = false
        hasCommandWriteCharacteristic = false
        discoveredNotifiable.removeAll()
        subscribedNotifiable.removeAll()
        optionalMemfaultFailed = false
    }

    mutating func noteOptionalMemfaultFailure() {
        optionalMemfaultFailed = true
    }

    mutating func notePrimaryServiceDiscovered() {
        hasDiscoveredPrimaryService = true
    }

    mutating func noteCommandWriteDiscovered() {
        hasCommandWriteCharacteristic = true
    }

    mutating func noteNotifiableDiscovered(_ uuid: CBUUID, isNotifying: Bool) {
        guard BandUUID.notifiable.contains(uuid) else { return }
        discoveredNotifiable.insert(uuid)
        if isNotifying {
            subscribedNotifiable.insert(uuid)
        }
    }

    mutating func noteSubscriptionState(_ uuid: CBUUID, isNotifying: Bool) {
        guard BandUUID.notifiable.contains(uuid) else { return }
        discoveredNotifiable.insert(uuid)
        if isNotifying {
            subscribedNotifiable.insert(uuid)
        } else {
            subscribedNotifiable.remove(uuid)
        }
    }

    /// Essential characteristics minimum: write (`fd4b0002`), response (`fd4b0003`), data (`fd4b0005`).
    var hasEssentialCharacteristics: Bool {
        hasDiscoveredPrimaryService
            && hasCommandWriteCharacteristic
            && discoveredNotifiable.contains(BandUUID.commandFrom)
            && discoveredNotifiable.contains(BandUUID.data)
    }

    /// Every discovered WHOOP notifiable characteristic must finish `setNotifyValue(true)`
    /// before protocol readiness is claimed, and at least `commandFrom` + `data` must be active.
    var requiredNotifiableCountRemaining: Int {
        var required: Set<CBUUID> = discoveredNotifiable.union([BandUUID.commandFrom, BandUUID.data])
        if optionalMemfaultFailed { required.remove(BandUUID.memfault) }
        return required.subtracting(subscribedNotifiable).count
    }

    var canBeginHello: Bool {
        canBeginHello(bondProbe: false)
    }

    /// Bond probes trigger the iOS Just-Works pairing prompt when characteristic
    /// subscription rejects unauthenticated access. Keep this exception so first-time
    /// pairing can proceed. For a normal HELLO, use the same notification readiness
    /// gate as HELLO confirmation: do not open the authenticated session while the
    /// data/events subscriptions (or another discovered vendor route) are pending.
    func canBeginHello(bondProbe: Bool) -> Bool {
        guard hasCommandWriteCharacteristic else { return false }
        if bondProbe { return true }
        return isSubscriptionReadyForHelloConfirmation
    }

    var isSubscriptionReadyForHelloConfirmation: Bool {
        hasEssentialCharacteristics && requiredNotifiableCountRemaining == 0
    }
}

/// Initial Gen5 vendor CCCD registration. Exactly one outstanding request;
/// never write a new registration until the previous callback settles. Match
/// OpenStrap's captured 600 ms / 500 ms pre/post registration pacing. Optional
/// Memfault refusal is not a prerequisite for the data or command routes.
struct BandInitialNotificationRegistration {
    enum Step: Equatable {
        case idle
        case wait(TimeInterval)
        case subscribe(CBUUID)
        case ready
    }

    static let order = [BandUUID.commandFrom, BandUUID.memfault, BandUUID.data, BandUUID.events]
    private var earliestStart: Date?
    private var readyAfter: Date?
    private var authenticationRetries: [CBUUID: Int] = [:]
    private(set) var pending: CBUUID?
    private(set) var optionalMemfaultFailed = false
    private(set) var ready = false

    mutating func next(available: Set<CBUUID>, active: Set<CBUUID>, now: Date) -> Step {
        guard available.contains(BandUUID.commandFrom), available.contains(BandUUID.data),
              pending == nil else { return .idle }
        if earliestStart == nil { earliestStart = now.addingTimeInterval(0.6) }
        if let earliestStart, earliestStart > now {
            return .wait(earliestStart.timeIntervalSince(now))
        }
        if let uuid = Self.order.first(where: {
            available.contains($0) && !active.contains($0)
                && !($0 == BandUUID.memfault && optionalMemfaultFailed)
        }) {
            ready = false
            readyAfter = nil
            pending = uuid
            return .subscribe(uuid)
        }
        if readyAfter == nil { readyAfter = now.addingTimeInterval(0.5) }
        if let readyAfter, readyAfter > now {
            return .wait(readyAfter.timeIntervalSince(now))
        }
        ready = true
        return .ready
    }

    /// Only the outstanding required CCCD may retry. Keep it pending so
    /// discovery callbacks cannot advance the serialized registration.
    mutating func retryAuthentication(_ uuid: CBUUID, transient: Bool) -> TimeInterval? {
        guard transient, pending == uuid,
              uuid == BandUUID.commandFrom || uuid == BandUUID.data || uuid == BandUUID.events,
              authenticationRetries[uuid, default: 0] < 2 else { return nil }
        authenticationRetries[uuid, default: 0] += 1
        return 1.5
    }

    @discardableResult
    mutating func complete(_ uuid: CBUUID, notifying: Bool) -> Bool {
        guard pending == uuid else { return false }
        pending = nil
        if uuid == BandUUID.memfault, !notifying { optionalMemfaultFailed = true }
        return true
    }
}

/// Coordinates CoreBluetooth `willRestoreState` without firing GATT calls prior to
/// `.poweredOn`, and tracks restored `.connecting` peripherals with a bounded timeout
/// so a stranded CoreBluetooth `.connecting` state recovers deterministically.
struct BandRestoredStateCoordinator: Equatable {
    struct RestoredEntry: Equatable {
        let identifier: UUID
        let name: String?
        let stateRaw: Int
        let generation: UInt64
    }

    enum RestoreAction: Equatable {
        case ignored
        case cancelUnwanted(UUID)
        case deferUntilPoweredOn(RestoredEntry)
        case handleConnectedImmediately(UUID)
        case connectDisconnectedImmediately(UUID)
        case monitorConnecting(UUID)
    }

    enum PoweredOnResumeAction: Equatable {
        case none
        case handleConnected(UUID)
        case connectDisconnected(UUID)
        case monitorConnectingWithTimeout(UUID)
        case cancelAndReconnect(UUID)
    }

    private(set) var pendingRestored: RestoredEntry?
    private(set) var awaitingPowerOn = false

    mutating func receiveRestoredPeripheral(
        identifier: UUID,
        name: String?,
        state: CBPeripheralState,
        preferredBandID: String?,
        explicitlyDisconnected: Bool,
        bondRecoveryPaused: Bool,
        centralPoweredOn: Bool,
        generation: UInt64
    ) -> RestoreAction {
        guard let preferredBandID, identifier.uuidString == preferredBandID else {
            return .ignored
        }
        if explicitlyDisconnected || bondRecoveryPaused {
            pendingRestored = nil
            awaitingPowerOn = false
            return state == .disconnected ? .ignored : .cancelUnwanted(identifier)
        }

        let entry = RestoredEntry(
            identifier: identifier,
            name: name,
            stateRaw: state.rawValue,
            generation: generation
        )

        guard centralPoweredOn else {
            pendingRestored = entry
            awaitingPowerOn = true
            return .deferUntilPoweredOn(entry)
        }

        pendingRestored = nil
        awaitingPowerOn = false
        switch state {
        case .connected:
            return .handleConnectedImmediately(identifier)
        case .connecting:
            pendingRestored = entry
            return .monitorConnecting(identifier)
        case .disconnected:
            return .connectDisconnectedImmediately(identifier)
        case .disconnecting:
            return .cancelUnwanted(identifier)
        @unknown default:
            return .connectDisconnectedImmediately(identifier)
        }
    }

    mutating func consumeOnPoweredOn(currentState: CBPeripheralState) -> PoweredOnResumeAction {
        guard let restored = pendingRestored else { return .none }
        pendingRestored = nil
        awaitingPowerOn = false
        switch currentState {
        case .connected:
            return .handleConnected(restored.identifier)
        case .connecting:
            pendingRestored = restored
            return .monitorConnectingWithTimeout(restored.identifier)
        case .disconnected:
            return .connectDisconnected(restored.identifier)
        case .disconnecting:
            return .cancelAndReconnect(restored.identifier)
        @unknown default:
            return .cancelAndReconnect(restored.identifier)
        }
    }

    mutating func clear() {
        pendingRestored = nil
        awaitingPowerOn = false
    }

    func matchesConnectingTimeout(identifier: UUID, generation: UInt64) -> Bool {
        guard let restored = pendingRestored else { return false }
        return restored.identifier == identifier
            && restored.generation == generation
            && restored.stateRaw == CBPeripheralState.connecting.rawValue
    }
}

/// Forces one explicit `setNotifyValue(false)` -> `setNotifyValue(true)` CCCD cycle
/// for restored peripherals whose CoreBluetooth characteristics report `isNotifying == true`
/// without delivering active notifications (proven in Dec 11 `ble-diagnostics.log` after
/// `willRestoreState`, and independently corroborated by NOOP #613).
struct RestoredCCCDRearmTracker: Equatable {
    enum DiscoveryAction: Equatable {
        case alreadyActive
        case enableNotify
        case cycleOffThenOn
    }

    private(set) var needsRearm = false
    private(set) var pendingOffUUIDs: Set<CBUUID> = []

    mutating func markRestoredSessionNeedsRearm() {
        needsRearm = true
        pendingOffUUIDs.removeAll()
    }

    mutating func reset() {
        needsRearm = false
        pendingOffUUIDs.removeAll()
    }

    mutating func clearPending(_ uuid: CBUUID) {
        pendingOffUUIDs.remove(uuid)
    }

    mutating func actionOnDiscovery(uuid: CBUUID, isNotifying: Bool) -> DiscoveryAction {
        guard isNotifying else { return .enableNotify }
        if needsRearm {
            pendingOffUUIDs.insert(uuid)
            return .cycleOffThenOn
        }
        return .alreadyActive
    }

    mutating func shouldReenableAfterNotifyState(uuid: CBUUID, isNotifying: Bool) -> Bool {
        if !isNotifying {
            return pendingOffUUIDs.remove(uuid) != nil
        }
        pendingOffUUIDs.remove(uuid)
        return false
    }
}

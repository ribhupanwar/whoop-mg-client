import Foundation

/// Consumer capabilities that justify holding live continuous band streams open.
/// Sleep/historical downloads use historical burst transfers (`history_sync`) rather
/// than indefinite live optical/IMU streaming unless a user-visible consumer holds a lease.
enum SensorConsumerLeaseKind: String, CaseIterable, Hashable, Codable, Sendable {
    /// Foreground STRAP UI displaying live BPM or sensor status.
    case foregroundDashboard
    /// Active iPhone-recorded workout session.
    case activeWorkout
    /// Apple Watch companion live workout / HR relay.
    case watchRelay
    /// Live autonomic stress monitor requiring continuous live RR intervals.
    case liveStressMonitor
    /// High-rate optical/IMU research or lab capture explicitly started by the user.
    case rawIMUCapture
    /// Short-lived foreground post-connect health probe.
    case postConnectHealthProbe

    var requiresRealtimeStream: Bool {
        switch self {
        case .foregroundDashboard, .activeWorkout, .watchRelay, .liveStressMonitor, .postConnectHealthProbe:
            return true
        case .rawIMUCapture:
            return true
        }
    }

    var requiresHighRateIMU: Bool {
        self == .rawIMUCapture
    }

    /// Critical user sessions that must remain active even under Low Power Mode or background.
    var isCriticalUserSession: Bool {
        switch self {
        case .activeWorkout, .watchRelay, .liveStressMonitor, .rawIMUCapture:
            return true
        case .foregroundDashboard, .postConnectHealthProbe:
            return false
        }
    }
}

/// Active lease handle returned to a consumer so it can release deterministically.
struct SensorConsumerLeaseToken: Hashable, Codable, Sendable {
    let id: UUID
    let kind: SensorConsumerLeaseKind
    let reason: String
    let acquiredAt: Date
    let expiresAt: Date?
}

/// Resulting desired BLE sensor configuration computed from active consumer leases and power state.
struct SensorStreamPlan: Equatable, Codable, Sendable {
    let enableRealtimeHRStream: Bool
    let enableHighRateIMUStream: Bool
    let activeConsumerKinds: Set<SensorConsumerLeaseKind>
    let suspendedForegroundOnlyCount: Int
    let hardwareCommandsSuppressedInBackground: Bool

    static let idle = SensorStreamPlan(
        enableRealtimeHRStream: false,
        enableHighRateIMUStream: false,
        activeConsumerKinds: [],
        suspendedForegroundOnlyCount: 0,
        hardwareCommandsSuppressedInBackground: true
    )
}

/// Battery- and thermal-aware budget governing non-critical cadence (UI publishing,
/// RR archive flushes, background opportunistic maintenance). Never weakens historical
/// durability (`PRAGMA synchronous=FULL`) or drops critical active workout/live leases.
struct StrapPowerBudgetPolicy: Equatable, Codable, Sendable {
    enum Tier: String, Codable, Sendable {
        case nominal
        case balancedSaver
        case lowPower
        case thermalConstrained
    }

    let tier: Tier
    let liveHUDPublishIntervalSeconds: TimeInterval
    let rrArchiveFlushIntervalSeconds: TimeInterval
    let allowOpportunisticBackgroundMaintenance: Bool
    let deferNonUrgentHistoryPolling: Bool

    static func evaluate(isForeground: Bool,
                         isLowPowerModeEnabled: Bool,
                         thermalState: ProcessInfo.ThermalState,
                         batteryLevel: Float?,
                         isCharging: Bool,
                         hasCriticalSensorLease: Bool) -> StrapPowerBudgetPolicy {
        let lowBattery = !isCharging && batteryLevel.map { $0 >= 0 && $0 <= 0.18 } ?? false

        if thermalState == .critical || thermalState == .serious {
            return StrapPowerBudgetPolicy(
                tier: .thermalConstrained,
                liveHUDPublishIntervalSeconds: hasCriticalSensorLease ? 1.0 : 2.0,
                rrArchiveFlushIntervalSeconds: 60.0,
                allowOpportunisticBackgroundMaintenance: false,
                deferNonUrgentHistoryPolling: !hasCriticalSensorLease && thermalState == .critical
            )
        }

        if isLowPowerModeEnabled || lowBattery {
            return StrapPowerBudgetPolicy(
                tier: .lowPower,
                liveHUDPublishIntervalSeconds: isForeground ? 1.0 : 2.0,
                rrArchiveFlushIntervalSeconds: 45.0,
                allowOpportunisticBackgroundMaintenance: false,
                deferNonUrgentHistoryPolling: !isForeground && !hasCriticalSensorLease
            )
        }

        if !isForeground {
            return StrapPowerBudgetPolicy(
                tier: .balancedSaver,
                liveHUDPublishIntervalSeconds: 2.0,
                rrArchiveFlushIntervalSeconds: 30.0,
                allowOpportunisticBackgroundMaintenance: isCharging || (batteryLevel ?? 1.0) >= 0.25,
                deferNonUrgentHistoryPolling: false
            )
        }

        return StrapPowerBudgetPolicy(
            tier: .nominal,
            liveHUDPublishIntervalSeconds: 0.5,
            rrArchiveFlushIntervalSeconds: 15.0,
            allowOpportunisticBackgroundMaintenance: true,
            deferNonUrgentHistoryPolling: false
        )
    }
}

/// Ref-counted registry separating live sensor consumer needs from background historical sync.
/// Thread-safe and testable without CoreBluetooth side effects.
final class LiveSensorLeaseRegistry {
    private let lock = NSLock()
    private var leases: [UUID: SensorConsumerLeaseToken] = [:]
    private(set) var isForeground: Bool = true
    private(set) var transitionLog: [String] = []

    func setForeground(_ foreground: Bool, now: Date = Date()) -> SensorStreamPlan {
        lock.lock()
        defer { lock.unlock() }
        if isForeground != foreground {
            isForeground = foreground
            recordLocked("\(Int(now.timeIntervalSince1970)): appState=\(foreground ? "foreground" : "background")")
        }
        return buildPlanLocked(now: now)
    }

    @discardableResult
    func acquireLease(_ kind: SensorConsumerLeaseKind,
                      reason: String,
                      ttlSeconds: TimeInterval? = nil,
                      now: Date = Date()) -> SensorConsumerLeaseToken {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: now)
        let expiry = ttlSeconds.map { now.addingTimeInterval(max(1, $0)) }
        let token = SensorConsumerLeaseToken(
            id: UUID(),
            kind: kind,
            reason: reason,
            acquiredAt: now,
            expiresAt: expiry
        )
        leases[token.id] = token
        recordLocked("\(Int(now.timeIntervalSince1970)): +\(kind.rawValue) (\(reason))")
        return token
    }

    func releaseLease(_ token: SensorConsumerLeaseToken, now: Date = Date()) -> SensorStreamPlan {
        lock.lock()
        defer { lock.unlock() }
        if leases.removeValue(forKey: token.id) != nil {
            recordLocked("\(Int(now.timeIntervalSince1970)): -\(token.kind.rawValue) (\(token.reason))")
        }
        pruneExpiredLocked(now: now)
        return buildPlanLocked(now: now)
    }

    func releaseAll(kind: SensorConsumerLeaseKind, now: Date = Date()) -> SensorStreamPlan {
        lock.lock()
        defer { lock.unlock() }
        let before = leases.count
        leases = leases.filter { $0.value.kind != kind }
        if leases.count != before {
            recordLocked("\(Int(now.timeIntervalSince1970)): -all:\(kind.rawValue)")
        }
        pruneExpiredLocked(now: now)
        return buildPlanLocked(now: now)
    }

    func currentPlan(now: Date = Date()) -> SensorStreamPlan {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: now)
        return buildPlanLocked(now: now)
    }

    func evaluatePowerBudget(isLowPowerModeEnabled: Bool,
                             thermalState: ProcessInfo.ThermalState,
                             batteryLevel: Float?,
                             isCharging: Bool,
                             now: Date = Date()) -> StrapPowerBudgetPolicy {
        lock.lock()
        pruneExpiredLocked(now: now)
        let foreground = isForeground
        let hasCritical = leases.values.contains { $0.kind.isCriticalUserSession }
        lock.unlock()
        return StrapPowerBudgetPolicy.evaluate(
            isForeground: foreground,
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalState: thermalState,
            batteryLevel: batteryLevel,
            isCharging: isCharging,
            hasCriticalSensorLease: hasCritical
        )
    }

    func activeLeaseCount(kind: SensorConsumerLeaseKind? = nil, now: Date = Date()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: now)
        guard let kind else { return leases.count }
        return leases.values.filter { $0.kind == kind }.count
    }

    private func pruneExpiredLocked(now: Date) {
        let expired = leases.values.filter { token in
            guard let expiresAt = token.expiresAt else { return false }
            return now >= expiresAt
        }
        for token in expired {
            leases.removeValue(forKey: token.id)
            recordLocked("\(Int(now.timeIntervalSince1970)): expired:\(token.kind.rawValue)")
        }
    }

    private func buildPlanLocked(now: Date) -> SensorStreamPlan {
        var effectiveKinds: Set<SensorConsumerLeaseKind> = []
        var suspendedForegroundCount = 0
        for lease in leases.values {
            if let exp = lease.expiresAt, now >= exp { continue }
            if !isForeground && !lease.kind.isCriticalUserSession {
                suspendedForegroundCount += 1
                continue
            }
            effectiveKinds.insert(lease.kind)
        }
        let enableRealtime = effectiveKinds.contains { $0.requiresRealtimeStream }
        let enableIMU = effectiveKinds.contains { $0.requiresHighRateIMU }
        return SensorStreamPlan(
            enableRealtimeHRStream: enableRealtime,
            enableHighRateIMUStream: enableIMU,
            activeConsumerKinds: effectiveKinds,
            suspendedForegroundOnlyCount: suspendedForegroundCount,
            hardwareCommandsSuppressedInBackground: !isForeground && effectiveKinds.isEmpty
        )
    }

    private func recordLocked(_ entry: String) {
        transitionLog.append(entry)
        if transitionLog.count > 200 {
            transitionLog.removeFirst(transitionLog.count - 200)
        }
    }
}

import Foundation
import XCTest
@testable import Strap

final class BatteryAndSensorLeaseRegressionTests: XCTestCase {
    func testForegroundDashboardSuspendsInBackgroundWhileCriticalWorkoutsStayActive() {
        let registry = LiveSensorLeaseRegistry()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let dashToken = registry.acquireLease(.foregroundDashboard, reason: "today-tab", now: t0)
        var plan = registry.currentPlan(now: t0)
        XCTAssertTrue(plan.enableRealtimeHRStream)
        XCTAssertFalse(plan.enableHighRateIMUStream)
        XCTAssertEqual(plan.suspendedForegroundOnlyCount, 0)
        XCTAssertFalse(plan.hardwareCommandsSuppressedInBackground)

        // Move app to background with only a foreground dashboard lease:
        // continuous real-time optical stream suspends without losing background history sync.
        plan = registry.setForeground(false, now: t0.addingTimeInterval(5))
        XCTAssertFalse(plan.enableRealtimeHRStream)
        XCTAssertEqual(plan.suspendedForegroundOnlyCount, 1)
        XCTAssertTrue(plan.hardwareCommandsSuppressedInBackground)

        // Acquire active workout lease while in background: critical consumer stays alive.
        let workoutToken = registry.acquireLease(.activeWorkout, reason: "outdoor-run", now: t0.addingTimeInterval(6))
        plan = registry.currentPlan(now: t0.addingTimeInterval(6))
        XCTAssertTrue(plan.enableRealtimeHRStream)
        XCTAssertFalse(plan.enableHighRateIMUStream)
        XCTAssertFalse(plan.hardwareCommandsSuppressedInBackground)
        XCTAssertEqual(plan.activeConsumerKinds, [.activeWorkout])

        // Acquire Watch relay & Live Stress leases simultaneously.
        let watchToken = registry.acquireLease(.watchRelay, reason: "watch-workout", now: t0.addingTimeInterval(7))
        let stressToken = registry.acquireLease(.liveStressMonitor, reason: "stress-live", now: t0.addingTimeInterval(8))
        let imuToken = registry.acquireLease(.rawIMUCapture, reason: "imu-lab", now: t0.addingTimeInterval(9))
        plan = registry.currentPlan(now: t0.addingTimeInterval(9))
        XCTAssertTrue(plan.enableRealtimeHRStream)
        XCTAssertTrue(plan.enableHighRateIMUStream)
        XCTAssertEqual(plan.activeConsumerKinds, [.activeWorkout, .watchRelay, .liveStressMonitor, .rawIMUCapture])

        // Releasing workout keeps watchRelay, stress, and imu intact (ref-counted safety).
        plan = registry.releaseLease(workoutToken, now: t0.addingTimeInterval(10))
        XCTAssertTrue(plan.enableRealtimeHRStream)
        XCTAssertTrue(plan.enableHighRateIMUStream)

        _ = registry.releaseLease(imuToken, now: t0.addingTimeInterval(11))
        plan = registry.releaseLease(stressToken, now: t0.addingTimeInterval(12))
        XCTAssertTrue(plan.enableRealtimeHRStream)
        XCTAssertFalse(plan.enableHighRateIMUStream)
        XCTAssertEqual(plan.activeConsumerKinds, [.watchRelay])

        plan = registry.releaseLease(watchToken, now: t0.addingTimeInterval(13))
        XCTAssertFalse(plan.enableRealtimeHRStream)
        XCTAssertTrue(plan.hardwareCommandsSuppressedInBackground)

        _ = registry.releaseLease(dashToken, now: t0.addingTimeInterval(14))
        XCTAssertEqual(registry.activeLeaseCount(now: t0.addingTimeInterval(14)), 0)
    }

    func testShortLivedProbeLeaseExpiresAutomaticallyByTTL() {
        let registry = LiveSensorLeaseRegistry()
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        _ = registry.acquireLease(.postConnectHealthProbe, reason: "hello-probe", ttlSeconds: 12, now: start)
        XCTAssertTrue(registry.currentPlan(now: start.addingTimeInterval(11)).enableRealtimeHRStream)

        let afterExpiry = registry.currentPlan(now: start.addingTimeInterval(12))
        XCTAssertFalse(afterExpiry.enableRealtimeHRStream)
        XCTAssertEqual(registry.activeLeaseCount(now: start.addingTimeInterval(12)), 0)
    }

    func testPowerBudgetRespectsThermalAndLowPowerWithoutDroppingActiveWorkoutSync() {
        let registry = LiveSensorLeaseRegistry()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        _ = registry.setForeground(false, now: t0)

        // Idle background under Low Power Mode defers non-urgent polling.
        let idleLowPower = registry.evaluatePowerBudget(
            isLowPowerModeEnabled: true,
            thermalState: .nominal,
            batteryLevel: 0.15,
            isCharging: false,
            now: t0
        )
        XCTAssertEqual(idleLowPower.tier, .lowPower)
        XCTAssertFalse(idleLowPower.allowOpportunisticBackgroundMaintenance)
        XCTAssertTrue(idleLowPower.deferNonUrgentHistoryPolling)

        // Critical workout or live stress keeps non-urgent polling allowed under Low Power Mode.
        let workout = registry.acquireLease(.activeWorkout, reason: "run", now: t0)
        let activeLowPower = registry.evaluatePowerBudget(
            isLowPowerModeEnabled: true,
            thermalState: .nominal,
            batteryLevel: 0.15,
            isCharging: false,
            now: t0
        )
        XCTAssertEqual(activeLowPower.tier, .lowPower)
        XCTAssertFalse(activeLowPower.deferNonUrgentHistoryPolling)

        // Critical thermal pressure still backs off opportunistic background maintenance.
        let thermalCritical = registry.evaluatePowerBudget(
            isLowPowerModeEnabled: false,
            thermalState: .critical,
            batteryLevel: 0.90,
            isCharging: true,
            now: t0
        )
        XCTAssertEqual(thermalCritical.tier, .thermalConstrained)
        XCTAssertFalse(thermalCritical.allowOpportunisticBackgroundMaintenance)

        _ = registry.releaseLease(workout, now: t0)
    }
}

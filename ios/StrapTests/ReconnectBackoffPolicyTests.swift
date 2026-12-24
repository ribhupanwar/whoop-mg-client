import Foundation
import XCTest
@testable import Strap

final class ReconnectBackoffPolicyTests: XCTestCase {

    func testFirstAuthenticatedDropAndFastFailurePolicy() {
        XCTAssertEqual(ReconnectBackoffPolicy.reconnectDelay(wasAuthenticated: true, fastFailure: false, attempt: 1), 0)
        XCTAssertEqual(ReconnectBackoffPolicy.reconnectDelay(wasAuthenticated: true, fastFailure: true, attempt: 1), 1)
        XCTAssertEqual(ReconnectBackoffPolicy.reconnectDelay(wasAuthenticated: true, fastFailure: true, attempt: 2), 2)
        XCTAssertEqual(ReconnectBackoffPolicy.reconnectDelay(wasAuthenticated: true, fastFailure: true, attempt: 6), 30)
        XCTAssertEqual(ReconnectBackoffPolicy.reconnectDelay(wasAuthenticated: false, fastFailure: true, attempt: 1), 30)
        XCTAssertEqual(ReconnectBackoffPolicy.reconnectDelay(wasAuthenticated: false, fastFailure: false, attempt: 1), 0)
        XCTAssertFalse(ReconnectBackoffPolicy.permitsRecovery(secondsSincePause: 599))
        XCTAssertTrue(ReconnectBackoffPolicy.permitsRecovery(secondsSincePause: 600))
    }

    func testRecoveryPauseExpirationPreventsIndefiniteStarvation() {
        let base = Date(timeIntervalSince1970: 10_000)
        XCTAssertFalse(ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: nil, now: base))
        XCTAssertTrue(ReconnectBackoffPolicy.permitsAutomaticRecovery(pausedAt: nil, now: base))

        // Inside 600s cooldown window: pause stays active.
        XCTAssertTrue(ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: base, now: base.addingTimeInterval(599)))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsAutomaticRecovery(pausedAt: base, now: base.addingTimeInterval(599)))

        // Backward clock skew fails closed until full cooldown elapses.
        XCTAssertTrue(ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: base, now: base.addingTimeInterval(-30)))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsAutomaticRecovery(pausedAt: base, now: base.addingTimeInterval(-30)))

        // At and past 600s: automatic recovery (foreground/background/restoration) is eligible again.
        XCTAssertFalse(ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: base, now: base.addingTimeInterval(600)))
        XCTAssertTrue(ReconnectBackoffPolicy.permitsAutomaticRecovery(pausedAt: base, now: base.addingTimeInterval(600)))
        XCTAssertFalse(ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: base, now: base.addingTimeInterval(3_600)))
        XCTAssertTrue(ReconnectBackoffPolicy.permitsAutomaticRecovery(pausedAt: base, now: base.addingTimeInterval(3_600)))
    }

    func testHealingProtectsOffBodyChargingAndBusyLink() {
        XCTAssertTrue(ReconnectBackoffPolicy.permitsStreamHealing(authenticated: true, explicitlyOffBody: false, charging: false, linkBusy: false))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsStreamHealing(authenticated: true, explicitlyOffBody: true, charging: false, linkBusy: false))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsStreamHealing(authenticated: true, explicitlyOffBody: false, charging: true, linkBusy: false))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsStreamHealing(authenticated: true, explicitlyOffBody: false, charging: false, linkBusy: true))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsStreamHealing(authenticated: false, explicitlyOffBody: false, charging: false, linkBusy: false))
    }

    func testSignalReadIsRateLimited() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(ReconnectBackoffPolicy.permitsSignalRead(now: now, lastRequest: nil))
        XCTAssertFalse(ReconnectBackoffPolicy.permitsSignalRead(now: now, lastRequest: now.addingTimeInterval(-59)))
        XCTAssertTrue(ReconnectBackoffPolicy.permitsSignalRead(now: now, lastRequest: now.addingTimeInterval(-60)))
    }

    func testDelaysFollowBoundedExponentialSchedule() {
        XCTAssertEqual(ReconnectBackoffPolicy.delays, [1, 2, 4, 8, 16, 30])
        XCTAssertEqual(ReconnectBackoffPolicy.maximumAttempts, 6)
    }

    func testDelayForAttemptReturnsExpectedValues() {
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 0), 1.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 1), 1.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 2), 2.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 3), 4.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 4), 8.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 5), 16.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 6), 30.0)
        // Values beyond maximum attempts clamp to 30.0s cap
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 7), 30.0)
        XCTAssertEqual(ReconnectBackoffPolicy.delay(forAttempt: 100), 30.0)
    }

    func testJitteredDelayRemainsWithinBoundedWindow() {
        for attempt in 1...6 {
            let base = ReconnectBackoffPolicy.delay(forAttempt: attempt)
            let lowerBound = base * 0.90 - 0.001
            let upperBound = base * 1.10 + 0.001
            for _ in 0..<50 {
                let jittered = ReconnectBackoffPolicy.jitteredDelay(forAttempt: attempt, jitterFraction: 0.10)
                XCTAssertGreaterThanOrEqual(jittered, lowerBound, "Attempt \(attempt) jittered delay below lower bound")
                XCTAssertLessThanOrEqual(jittered, upperBound, "Attempt \(attempt) jittered delay above upper bound")
            }
        }
    }
}

import Foundation

/// Bounded exponential reconnect schedule for a remembered WHOOP peripheral.
///
/// Ported from verified DSTA / OpenStrap Edge implementations:
/// [1s, 2s, 4s, 8s, 16s, 30s]
///
/// Kept pure and deterministic so retry limits, backoff delays, and jitter bounds
/// can be thoroughly verified in unit tests without CoreBluetooth dependencies.
public enum ReconnectBackoffPolicy {
    /// Bounded retry delays in seconds.
    public static let delays: [TimeInterval] = [1, 2, 4, 8, 16, 30]

    /// Maximum configured attempt index.
    public static var maximumAttempts: Int { delays.count }

    /// Returns the recommended delay in seconds for the given 1-based attempt count.
    /// Attempt 1: 1s, Attempt 2: 2s, Attempt 3: 4s, Attempt 4: 8s, Attempt 5: 16s, Attempt 6+: 30s.
    public static func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return delays[0] }
        let index = min(attempt - 1, delays.count - 1)
        return delays[index]
    }

    /// A working link that drops should immediately leave a pending OS request.
    /// Fast failures need a cooldown to avoid repeated radio/bond attempts.
    public static func reconnectDelay(wasAuthenticated: Bool, fastFailure: Bool,
                                      attempt: Int) -> TimeInterval {
        if fastFailure && !wasAuthenticated { return 30 }
        if fastFailure && wasAuthenticated { return delay(forAttempt: attempt) }
        // A saved peripheral's long-lived pending request is the reconnect
        // mechanism, including after a non-fast failed connection.
        return 0
    }

    /// The cooldown deadline is independent of a scheduled DispatchWorkItem.
    /// Radio interruptions cancel the wake, not the retry floor.
    enum CooldownWakeAction: Equatable {
        case noActiveFloor
        case hold
        case keepExisting
        case arm(after: TimeInterval)
    }

    static func cooldownWakeAction(notBefore: Date?, now: Date,
                                   wakeArmed: Bool, eligible: Bool) -> CooldownWakeAction {
        guard let notBefore, now < notBefore else { return .noActiveFloor }
        guard eligible else { return .hold }
        if wakeArmed { return .keepExisting }
        return .arm(after: notBefore.timeIntervalSince(now))
    }

    /// Pending work must still be the same unique wake, deadline and remembered peer.
    /// The caller separately checks the existing connection-generation gate.
    static func matchesCooldownWake(deadline: Date, peer: String, wakeID: UUID,
                                    currentDeadline: Date?, currentPeer: String?,
                                    currentWakeID: UUID?) -> Bool {
        currentDeadline == deadline && currentPeer == peer && currentWakeID == wakeID
    }

    /// Suppress HR-only healing when the band has explicitly reported that
    /// it is off-body or charging, or an authenticated transfer owns the link.
    public static func permitsStreamHealing(authenticated: Bool, explicitlyOffBody: Bool,
                                            charging: Bool, linkBusy: Bool) -> Bool {
        authenticated && !explicitlyOffBody && !charging && !linkBusy
    }

    public static func permitsSignalRead(now: Date, lastRequest: Date?) -> Bool {
        lastRequest.map { now.timeIntervalSince($0) >= 60 } ?? true
    }

    /// Cooldown floor (seconds) before a paused handshake recovery may attempt
    /// one bounded retry probe.
    public static let recoveryCooldownSeconds: TimeInterval = 600

    /// A paused handshake is eligible for one bounded recovery attempt per floor.
    public static func permitsRecovery(secondsSincePause: TimeInterval) -> Bool {
        secondsSincePause >= recoveryCooldownSeconds
    }

    /// Returns whether a persisted handshake/bond recovery pause is still inside
    /// its cooldown window. Backward clock skew fails closed (remains paused)
    /// until the elapsed interval reaches `recoveryCooldownSeconds`.
    public static func isRecoveryPauseActive(pausedAt: Date?, now: Date = Date()) -> Bool {
        guard let pausedAt else { return false }
        return !permitsRecovery(secondsSincePause: now.timeIntervalSince(pausedAt))
    }

    /// Returns whether automatic foreground, background, or CoreBluetooth
    /// restoration recovery is permitted right now.
    public static func permitsAutomaticRecovery(pausedAt: Date?, now: Date = Date()) -> Bool {
        !isRecoveryPauseActive(pausedAt: pausedAt, now: now)
    }

    /// Returns the delay with up to ±10% jitter applied to prevent connection storming.
    public static func jitteredDelay(forAttempt attempt: Int, jitterFraction: Double = 0.10) -> TimeInterval {
        let base = delay(forAttempt: attempt)
        let span = base * min(max(jitterFraction, 0.0), 0.25)
        let delta = Double.random(in: -span...span)
        return max(0.5, base + delta)
    }
}

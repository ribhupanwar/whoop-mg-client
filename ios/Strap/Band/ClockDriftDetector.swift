import Foundation

/// Clock drift detection and crystal drift bound monitoring.
///
/// Derived from Sixteen 2.0.11 clean-room reverse engineering:
/// - "agrees with this phone by %d s, which no honest crystal drift explains.
///    Timestamp drops will not count toward the ingest quarantine while this holds,
///    and SET_CLOCK is postponed."
/// - `whoop.clockDriftSec`
///
/// Physical justification:
/// Wearable 32.768 kHz quartz crystals have standard tolerances of ~20 ppm, drifting
/// at most 1-2 seconds per day (<60 seconds per month). Clock discrepancies exceeding
/// 300 seconds indicate clock uninitialization, NTP steps, or timezone corruption.
/// Anomalous drift must not route historical samples into ingest quarantine, and
/// SET_CLOCK must be postponed while offloads are in flight to prevent timestamp tearing.
public struct ClockDriftObservation: Equatable {
    public let phoneUnix: Int
    public let strapUnix: Int
    public let driftSeconds: Int
    public let isCrystalDriftPlausible: Bool
    public let shouldQuarantineTimestampDrops: Bool
    public let shouldPostponeSetClock: Bool

    public init(
        phoneUnix: Int,
        strapUnix: Int,
        driftSeconds: Int,
        isCrystalDriftPlausible: Bool,
        shouldQuarantineTimestampDrops: Bool,
        shouldPostponeSetClock: Bool
    ) {
        self.phoneUnix = phoneUnix
        self.strapUnix = strapUnix
        self.driftSeconds = driftSeconds
        self.isCrystalDriftPlausible = isCrystalDriftPlausible
        self.shouldQuarantineTimestampDrops = shouldQuarantineTimestampDrops
        self.shouldPostponeSetClock = shouldPostponeSetClock
    }
}

public struct ClockDriftDetector: Equatable {
    public static let defaultMaxCrystalDriftSeconds = 300

    public let maxCrystalDriftSeconds: Int
    public private(set) var lastDriftSeconds: Int?
    public private(set) var lastObservation: ClockDriftObservation?

    public init(maxCrystalDriftSeconds: Int = defaultMaxCrystalDriftSeconds) {
        self.maxCrystalDriftSeconds = maxCrystalDriftSeconds
    }

    /// Evaluate clock difference between host and wearable peripheral.
    public mutating func observe(
        phoneUnix: Int,
        strapUnix: Int,
        isOffloadActive: Bool = false
    ) -> ClockDriftObservation {
        let drift = phoneUnix - strapUnix
        lastDriftSeconds = drift

        let absDrift = abs(drift)
        let isPlausible = absDrift <= maxCrystalDriftSeconds

        // Anomalous drift (>300s) does not poison ingest quarantine, and postpones SET_CLOCK.
        let shouldQuarantine = isPlausible
        let shouldPostpone = isOffloadActive || (!isPlausible)

        let obs = ClockDriftObservation(
            phoneUnix: phoneUnix,
            strapUnix: strapUnix,
            driftSeconds: drift,
            isCrystalDriftPlausible: isPlausible,
            shouldQuarantineTimestampDrops: shouldQuarantine,
            shouldPostponeSetClock: shouldPostpone
        )
        lastObservation = obs
        return obs
    }

    public mutating func reset() {
        lastDriftSeconds = nil
        lastObservation = nil
    }
}

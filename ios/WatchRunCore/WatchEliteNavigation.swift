import Foundation

/// Watch GPS signal readiness derived from fix freshness and horizontal accuracy.
enum WatchGPSReadiness: String, Equatable {
    case searching
    case fair
    case locked
    case stale

    var label: String {
        switch self {
        case .searching: return "Searching GPS"
        case .fair: return "GPS Fair"
        case .locked: return "GPS Locked"
        case .stale: return "GPS Stale"
        }
    }

    static func evaluate(fix: WatchFix?, now: Date) -> WatchGPSReadiness {
        guard let fix, fix.validCoordinate, fix.accuracy >= 0 else { return .searching }
        let age = now.timeIntervalSince(fix.date)
        guard age.isFinite, age >= -1 else { return .searching }
        if age > 15 { return .stale }
        if fix.accuracy <= 12 { return .locked }
        if fix.accuracy <= 20 { return .fair }
        return .searching
    }
}

/// Only fresh in-session observations may be shown as live.
/// This gate does not change stored historical metrics.
enum WatchSensorFreshness {
    static func value(_ value: Double?, measuredAt: Date?, activeSince: Date?,
                      now: Date, range: ClosedRange<Double>) -> Double? {
        guard let value, let measuredAt, let activeSince,
              value.isFinite, range.contains(value), measuredAt >= activeSince,
              (-1...20).contains(now.timeIntervalSince(measuredAt)) else { return nil }
        return value
    }
}

/// Rolling-window pace smoother that rejects implausible GPS spikes and computes
/// distance-weighted pace (seconds per km) over the most recent active window.
struct WatchPaceSmoother {
    private var samples: [WatchFix] = []
    private let windowSeconds: TimeInterval

    init(windowSeconds: TimeInterval = 18) {
        self.windowSeconds = max(5, windowSeconds)
    }

    mutating func reset() {
        samples.removeAll()
    }

    mutating func push(_ fix: WatchFix) -> Double? {
        guard fix.validCoordinate, (0...20).contains(fix.accuracy) else { return currentPace }
        if let last = samples.last {
            let dt = fix.date.timeIntervalSince(last.date)
            if dt <= 0 { return currentPace }
            if dt > 15 {
                samples = [fix]
                return nil
            }
            let dist = last.distance(to: fix)
            if dist / dt > 12 { return currentPace }
        }
        samples.append(fix)
        let cutoff = fix.date.addingTimeInterval(-windowSeconds)
        while samples.count > 2, let first = samples.first, first.date < cutoff {
            samples.removeFirst()
        }
        return currentPace
    }

    var currentPace: Double? {
        guard samples.count >= 2, let first = samples.first, let last = samples.last else { return nil }
        let dt = last.date.timeIntervalSince(first.date)
        guard dt >= 3 else { return nil }
        var totalMeters = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) {
            totalMeters += a.distance(to: b)
        }
        guard totalMeters >= 10 else { return nil }
        let pace = 1000.0 * dt / totalMeters
        return (100...1_800).contains(pace) ? pace : nil
    }
}

/// Compares actual run progress against a target pace (race ghost).
struct WatchRaceGhost: Equatable {
    /// Positive = behind ghost (slower), negative = ahead of ghost (faster).
    let deltaSeconds: TimeInterval
    /// Positive = ahead of ghost in meters, negative = behind ghost in meters.
    let deltaMeters: Double

    var isAhead: Bool { deltaSeconds <= 0 }

    static func evaluate(distanceMeters: Double,
                         elapsedSeconds: TimeInterval,
                         targetPaceSecondsPerKm: Double) -> WatchRaceGhost? {
        guard distanceMeters.isFinite, elapsedSeconds.isFinite, targetPaceSecondsPerKm.isFinite,
              distanceMeters >= 100, elapsedSeconds >= 20,
              (120...1_200).contains(targetPaceSecondsPerKm) else { return nil }
        let expectedTimeAtDistance = (distanceMeters / 1000.0) * targetPaceSecondsPerKm
        let deltaSeconds = elapsedSeconds - expectedTimeAtDistance
        let expectedDistanceAtTime = (elapsedSeconds / targetPaceSecondsPerKm) * 1000.0
        let deltaMeters = distanceMeters - expectedDistanceAtTime
        return WatchRaceGhost(deltaSeconds: deltaSeconds, deltaMeters: deltaMeters)
    }
}

/// Terrain-aware Grade-Adjusted Pace (GAP) using Minetti's polynomial cost ratio
/// ONLY when validated elevation data is available.
enum WatchTerrainPacing {
    /// Returns grade-adjusted pace (s/km) if elevation delta & distance are valid and plausible.
    /// Returns `nil` when elevation is unavailable or grade is outside `[-0.35, +0.35]`.
    static func gradeAdjustedPace(paceSecondsPerKm: Double?,
                                  distanceMeters: Double,
                                  elevationDeltaMeters: Double?) -> Double? {
        guard let pace = paceSecondsPerKm, let dElev = elevationDeltaMeters,
              pace.isFinite, distanceMeters.isFinite, dElev.isFinite,
              (100...1_800).contains(pace), distanceMeters >= 50 else { return nil }
        let grade = dElev / distanceMeters
        guard (-0.35...0.35).contains(grade) else { return nil }
        // Minetti (2002) polynomial cost of running relative to flat (3.6 J/kg/m)
        let g = grade
        let cost = 155.4 * pow(g, 5) - 30.4 * pow(g, 4) - 43.3 * pow(g, 3) + 46.3 * pow(g, 2) + 19.5 * g + 3.6
        let ratio = cost / 3.6
        guard ratio.isFinite, ratio > 0.4 else { return nil }
        // Uphill costs more (ratio > 1), so equivalent flat pace is faster (smaller s/km).
        return pace / ratio
    }
}

/// Back-to-start navigation state computed from recorded breadcrumbs.
struct WatchBackToStart: Equatable {
    let retraceSegments: [[WatchFix]]
    let distanceToStartMeters: Double
    let bearingDegrees: Double
    let arrived: Bool

    static func evaluate(breadcrumbs: [[WatchFix]], currentFix: WatchFix?) -> WatchBackToStart? {
        guard let start = breadcrumbs.first(where: { !$0.isEmpty })?.first,
              let fix = currentFix, fix.validCoordinate else { return nil }
        let retrace = Array(breadcrumbs.reversed().map { Array($0.reversed()) }).filter { !$0.isEmpty }
        let dist = fix.distance(to: start)
        let bearing = fix.bearingDegrees(to: start)
        return WatchBackToStart(retraceSegments: retrace,
                                distanceToStartMeters: dist,
                                bearingDegrees: bearing,
                                arrived: dist <= 25)
    }
}

/// Watch-local qualified cardiovascular effort (0–21) computed only when valid HR anchors
/// (restingHR, maxHR) and active HR samples are present. Never modifies frozen STRAP iOS algorithms.
struct WatchQualifiedEffort {
    private var trimp: Double = 0
    private var lastSampleDate: Date?
    private(set) var qualifiedSamples: Int = 0

    var strain: Double? {
        guard qualifiedSamples >= 3, trimp.isFinite else { return nil }
        let raw = 21.0 * (1.0 - exp(-trimp / 116.0))
        return min(21.0, max(0.0, (raw * 10).rounded() / 10))
    }

    mutating func reset() {
        trimp = 0
        lastSampleDate = nil
        qualifiedSamples = 0
    }

    mutating func record(bpm: Double, at date: Date, restingHR: Double, maxHR: Double) {
        guard bpm.isFinite, restingHR.isFinite, maxHR.isFinite,
              maxHR > restingHR + 20, (35...230).contains(bpm) else { return }
        defer { lastSampleDate = date }
        guard let prev = lastSampleDate else {
            qualifiedSamples += 1
            return
        }
        let dtMin = date.timeIntervalSince(prev) / 60.0
        guard dtMin > 0, dtMin <= 2.0 else { return }
        let hrr = min(1.0, max(0.0, (bpm - restingHR) / (maxHR - restingHR)))
        if hrr >= 0.25 {
            trimp += dtMin * hrr * 0.64 * exp(1.92 * hrr)
        }
        qualifiedSamples += 1
    }
}

/// Battery-aware sampling and display policy for standalone LTE Watch runs.
struct WatchBatteryPolicy: Equatable {
    enum Mode: String, Equatable {
        case normal
        case saver
        case ambient
    }

    let mode: Mode
    let uiRefreshSeconds: TimeInterval
    let gpsDistanceFilterMeters: Double
    let navCheckIntervalSeconds: TimeInterval

    static func evaluate(batteryLevel: Float?,
                         lowPowerMode: Bool,
                         isLuminanceReduced: Bool) -> WatchBatteryPolicy {
        if isLuminanceReduced {
            return WatchBatteryPolicy(mode: .ambient,
                                      uiRefreshSeconds: 5,
                                      gpsDistanceFilterMeters: (lowPowerMode || (batteryLevel ?? 1) <= 0.20) ? 10 : 5,
                                      navCheckIntervalSeconds: 8)
        }
        let lowBattery = batteryLevel.map { $0 >= 0 && $0 <= 0.20 } ?? false
        if lowPowerMode || lowBattery {
            return WatchBatteryPolicy(mode: .saver,
                                      uiRefreshSeconds: 5,
                                      gpsDistanceFilterMeters: 10,
                                      navCheckIntervalSeconds: 8)
        }
        return WatchBatteryPolicy(mode: .normal,
                                  uiRefreshSeconds: 1,
                                  gpsDistanceFilterMeters: 3,
                                  navCheckIntervalSeconds: 4)
    }
}

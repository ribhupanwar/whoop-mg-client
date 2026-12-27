import Foundation

/// Persisted lower-bound step count from on-band v18 counter observations.
/// This is deliberately not presented as a complete WHOOP daily step total.
/// All state is actor-isolated; history persistence must succeed before ingest.
actor DailyStepLedger {
    private struct Observation: Codable, Equatable {
        let unix: Int
        let counter: Int? // nil is a permanent tombstone for conflicting / off-wrist / unsupported replays
        let sourceRaw: Int?

        init(unix: Int, counter: Int?, sourceRaw: Int? = nil) {
            self.unix = unix
            self.counter = counter
            self.sourceRaw = sourceRaw
        }
    }

    private struct Day: Codable {
        let start: Date
        var observations: [Observation]
    }

    private let defaults: UserDefaults
    private var key: String
    private var days: [Day]

    private static func storageKey(deviceID: String?, sourceEpoch: Int = 0) -> String {
        if let deviceID, !deviceID.isEmpty {
            return "strap.steps.counterObservations.v2.\(deviceID).epoch\(sourceEpoch)"
        }
        return "strap.steps.counterObservations.v1"
    }

    init(defaults: UserDefaults = .standard, deviceID: String? = nil, sourceEpoch: Int = 0) {
        self.defaults = defaults
        let initialKey = Self.storageKey(deviceID: deviceID, sourceEpoch: sourceEpoch)
        self.key = initialKey
        if let bytes = defaults.data(forKey: initialKey),
           let decoded = try? JSONDecoder().decode([Day].self, from: bytes) {
            days = decoded
        } else {
            days = []
        }
    }

    func setDeviceScope(_ deviceID: String?, sourceEpoch: Int = 0) {
        let nextKey = Self.storageKey(deviceID: deviceID, sourceEpoch: sourceEpoch)
        guard nextKey != key else { return }
        key = nextKey
        if let bytes = defaults.data(forKey: nextKey),
           let decoded = try? JSONDecoder().decode([Day].self, from: bytes) {
            days = decoded
        } else {
            days = []
        }
    }

    /// Merge all readings by timestamp in O(existing + incoming) rather than
    /// scanning per-day arrays for every 1 Hz packet. A disputed or off-wrist second
    /// stays invalid even when its original payload is replayed later.
    func ingest(_ samples: [V18Sample], calendar: Calendar = .current, now: Date = Date()) {
        let cutoffDate = calendar.date(byAdding: .day, value: -2,
                                       to: calendar.startOfDay(for: now)) ?? .distantPast
        let cutoff = Int(cutoffDate.timeIntervalSince1970)
        var bySecond: [Int: Observation] = [:]
        var changed = false

        for day in days {
            for observation in day.observations {
                guard observation.unix >= cutoff else {
                    changed = true
                    continue
                }
                if let previous = bySecond[observation.unix] {
                    if previous.counter != observation.counter || previous.sourceRaw != observation.sourceRaw {
                        bySecond[observation.unix] = Observation(unix: observation.unix, counter: nil, sourceRaw: nil)
                        changed = true
                    }
                } else {
                    bySecond[observation.unix] = observation
                }
            }
        }

        let incomingBySecond = Dictionary(grouping: samples.filter { $0.unix >= cutoff }, by: { $0.unix })
        for (unix, batch) in incomingBySecond {
            let hasOffWrist = batch.contains(where: { !$0.wearing })
            let hasUnsupportedSource = batch.contains(where: {
                !StepCounter.isQualifiedStepSource($0.auxiliaryDiagnostics?.stepOverrideRaw)
            })
            if hasOffWrist || hasUnsupportedSource {
                if bySecond[unix] == nil || bySecond[unix]?.counter != nil {
                    bySecond[unix] = Observation(unix: unix, counter: nil, sourceRaw: nil)
                    changed = true
                }
                continue
            }

            let validEntries = batch.compactMap { sample -> (counter: Int, source: Int?)? in
                guard let counter = sample.stepCounter,
                      (0..<StepCounter.modulus).contains(counter) else { return nil }
                return (counter, sample.auxiliaryDiagnostics?.stepOverrideRaw)
            }
            guard !validEntries.isEmpty else { continue }

            let distinctCounters = Set(validEntries.map(\.counter))
            let distinctSources = Set(validEntries.map(\.source))
            if distinctCounters.count > 1 || distinctSources.count > 1 {
                if bySecond[unix] == nil || bySecond[unix]?.counter != nil {
                    bySecond[unix] = Observation(unix: unix, counter: nil, sourceRaw: nil)
                    changed = true
                }
                continue
            }

            let candidate = validEntries[0].counter
            let candidateSource = validEntries[0].source
            if let previous = bySecond[unix] {
                if previous.counter != nil &&
                    (previous.counter != candidate || previous.sourceRaw != candidateSource) {
                    bySecond[unix] = Observation(unix: unix, counter: nil, sourceRaw: nil)
                    changed = true
                }
            } else {
                bySecond[unix] = Observation(unix: unix, counter: candidate, sourceRaw: candidateSource)
                changed = true
            }
        }
        guard changed else { return }

        // Write only after a successful merge, as one atomic UserDefaults value.
        // Calendar bucket keys are presentation hints: timestamps remain canonical
        // so timezone changes never reassign a delta across the local midnight.
        var grouped: [Date: [Observation]] = [:]
        for observation in bySecond.values {
            let start = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(observation.unix)))
            grouped[start, default: []].append(observation)
        }
        days = grouped.map { start, observations in
            Day(start: start, observations: observations.sorted { $0.unix < $1.unix })
        }.sorted { $0.start < $1.start }
        if let bytes = try? JSONEncoder().encode(days) {
            defaults.set(bytes, forKey: key)
        }
    }

    struct TodaySnapshot: Equatable {
        let steps: Int?
        let lastObservedAt: Date?
        let lastIncreaseAt: Date?
    }

    /// A change of timezone is evaluated from absolute timestamps, not from
    /// the saved day bucket. Unknown observations are never treated as zero.
    func capturedToday(now: Date = Date(), calendar: Calendar = .current) -> Int? {
        todaySnapshot(now: now, calendar: calendar).steps
    }

    func todaySnapshot(now: Date = Date(), calendar: Calendar = .current) -> TodaySnapshot {
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            return TodaySnapshot(steps: nil, lastObservedAt: nil, lastIncreaseAt: nil)
        }
        let lower = Int(start.timeIntervalSince1970)
        let upper = Int(end.timeIntervalSince1970)
        var bySecond: [Int: Observation] = [:]

        for day in days {
            for observation in day.observations where observation.unix >= lower && observation.unix < upper {
                if let previous = bySecond[observation.unix] {
                    if previous.counter != observation.counter || previous.sourceRaw != observation.sourceRaw {
                        bySecond[observation.unix] = Observation(unix: observation.unix, counter: nil, sourceRaw: nil)
                    }
                } else {
                    bySecond[observation.unix] = observation
                }
            }
        }

        return Self.snapshot(bySecond.values.sorted { $0.unix < $1.unix })
    }

    /// The durable source-qualified projection uses the same counter math and
    /// continuity rules as the existing ledger. Unproven raw rows are supplied
    /// as barriers by the archive query, not attributed to the selected band.
    static func durableSnapshot(_ evidence: [DurableStepObservation], source: String) -> TodaySnapshot {
        guard let source = DurableStepObservation.verifiedSource(source) else {
            return .init(steps: nil, lastObservedAt: nil, lastIncreaseAt: nil)
        }
        return snapshot(evidence.compactMap { row in
            guard row.source == source else {
                return Observation(unix: row.unix, counter: nil, sourceRaw: nil)
            }
            if row.state == .noCounter { return nil }
            return Observation(unix: row.unix, counter: row.state == .counter ? row.counter : nil,
                               sourceRaw: row.state == .counter ? row.selector : nil)
        }.sorted { $0.unix < $1.unix })
    }

    private static func snapshot(_ observations: [Observation]) -> TodaySnapshot {
        var previous: (unix: Int, counter: Int, sourceRaw: Int?)?
        var captured = 0
        var sawValid = false
        var lastObservedAt: Date?
        var lastIncreaseAt: Date?
        for observation in observations {
            let unix = observation.unix
            guard let counter = observation.counter,
                  StepCounter.isQualifiedStepSource(observation.sourceRaw) else {
                previous = nil
                continue
            }
            sawValid = true
            lastObservedAt = Date(timeIntervalSince1970: Double(unix))
            if let prior = previous, prior.sourceRaw == observation.sourceRaw {
                let seconds = unix - prior.unix
                if seconds > 0 && seconds <= 10 {
                    let delta = StepCounter.delta(from: prior.counter, to: counter, seconds: seconds)
                    if delta <= StepCounter.maxStepsPerSecond * seconds {
                        captured += delta
                        if delta > 0 { lastIncreaseAt = Date(timeIntervalSince1970: Double(unix)) }
                    }
                }
            }
            previous = (unix, counter, observation.sourceRaw)
        }
        return TodaySnapshot(steps: sawValid ? captured : nil,
                             lastObservedAt: lastObservedAt, lastIncreaseAt: lastIncreaseAt)
    }

    /// Two independently verified capture totals must not be added: their
    /// observation windows can overlap. Their maximum remains a lower bound.
    static func bestRecordedMinimum(archive: Int?, ledger: Int?) -> Int? {
        [archive, ledger].compactMap { $0 }.filter { $0 >= 0 }.max()
    }
}

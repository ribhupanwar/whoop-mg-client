import Foundation

/// Research-only causal repetition counter. Thresholds and axis selection
/// must be fitted independently of the stream being counted.
struct StrengthRepetitionReference {
    struct Policy: Equatable {
        let low: Double
        let high: Double
        let minimum: Int
        let maximum: Int

        init?(low: Double, high: Double, minimum: Int, maximum: Int) {
            guard low.isFinite, high.isFinite, low < high,
                  minimum > 0, maximum >= minimum else { return nil }
            self.low = low
            self.high = high
            self.minimum = minimum
            self.maximum = maximum
        }
    }

    struct Repetition: Equatable {
        let start: Int
        let peak: Int
        let end: Int
    }

    enum InputError: Error { case invalidOrder }
    private let policy: Policy
    private var previous: Int?
    private var start: Int?
    private var peak: Int?

    init(policy: Policy) { self.policy = policy }

    mutating func reset() {
        start = nil
        peak = nil
    }

    mutating func consume(tick: Int, value: Double?, valid: Bool = true) throws -> Repetition? {
        guard tick >= 0, previous.map({ tick > $0 }) ?? true else { throw InputError.invalidOrder }
        if let previous, tick - previous != 1 { reset() }
        previous = tick
        guard valid, let value, value.isFinite else {
            reset()
            return nil
        }
        if let start, tick - start > policy.maximum { reset() }
        if value <= policy.low {
            var result: Repetition?
            if let start, let peak, tick - start >= policy.minimum {
                result = Repetition(start: start, peak: peak, end: tick)
            }
            start = tick
            peak = nil
            return result
        }
        if start != nil, peak == nil, value >= policy.high { peak = tick }
        return nil
    }
}

/// Native R21 research adapter, not a workout classifier or live BLE caller.
/// One already CRC-verified acquisition block at a time; external causal
/// classification and independently fitted MG-domain policies are required.
/// Output is never persisted, notified, or substituted for production metrics.
struct StrengthR21ShadowReference {
    static let domain = "strap-r21-decoder-100hz-strength-v1"

    struct AxisPolicy {
        let axis: Int
        let polarity: Double
        let repetition: StrengthRepetitionReference.Policy

        init?(domain: String, axis: Int, polarity: Double,
              repetition: StrengthRepetitionReference.Policy) {
            guard domain == StrengthR21ShadowReference.domain,
                  (0..<6).contains(axis), polarity == 1 || polarity == -1 else { return nil }
            self.axis = axis
            self.polarity = polarity
            self.repetition = repetition
        }
    }

    enum Evidence {
        case exercise(String)
        case rest
        case unknown
    }

    struct Observation {
        /// Nominal 100 Hz Unix-second ticks; add subsecondQ15 / 32768 s
        /// to recover the acquisition clock phase for a continuous run.
        let subsecondQ15: UInt16
        let observedAt: Int
        let qualified: Bool
        let repetitions: [StrengthRepetitionReference.Repetition]
        let setEvents: [StrengthSetReference.Event]
    }

    private struct Header {
        let unix: UInt32
        let subsecond: UInt16
        let index: UInt32
        let metadata: Gen5IMUBuffer.RawMetadata?
    }

    private let policies: [String: AxisPolicy]
    private var previous: Header?
    private var counter: StrengthRepetitionReference?
    private var label: String?
    private var sets: StrengthSetReference
    private var closed = false

    init?(policies: [String: AxisPolicy], minimumWindows: Int = 2, minimumReps: Int = 2) {
        guard !policies.isEmpty, policies.keys.allSatisfy({ !$0.isEmpty }),
              let sets = StrengthSetReference(width: 100, minimumWindows: minimumWindows,
                                              minimumReps: minimumReps) else { return nil }
        self.policies = policies
        self.sets = sets
    }

    private mutating func resetCounter() {
        counter = nil
        label = nil
    }

    /// The caller establishes frame CRC, band identity and causal evidence
    /// as of the end of this block. Historical replay remains historical:
    /// observedAt is an acquisition clock boundary, not phone receipt time.
    /// Out-of-order and duplicate seconds never advance the detector.
    mutating func consumeVerifiedBlock(_ block: Gen5IMUBuffer, wearing: Bool?,
                                       evidence: Evidence) throws -> Observation? {
        guard !closed, previous.map({ block.unix > $0.unix }) ?? true else { return nil }
        let start = Int(block.unix) * 100
        let end = start + 100
        let h = Header(unix: block.unix, subsecond: block.rawSubsecond,
                       index: block.recordIndex, metadata: block.rawMetadata)
        let discontinuity = previous.map {
            UInt64(h.unix) != UInt64($0.unix) + 1 ||
            h.subsecond != $0.subsecond || h.index != ($0.index &+ 1) ||
            h.metadata != $0.metadata
        } ?? false
        let adjacent = previous.map { UInt64(h.unix) == UInt64($0.unix) + 1 } ?? false
        previous = h
        if discontinuity { resetCounter() }

        let axes = block.accelerationG + block.angularVelocityDPS
        let qualified = wearing == true && block.hasNominal100HzRhythmEvidence &&
            block.rawMetadata?.gyroPrefix.count == 12 &&
            block.rawMetadata?.gyroODRHz == 100 && block.rawMetadata?.gyroCountRaw == 100 &&
            block.gyroRailSampleCount == 0 && axes.count == 6 &&
            axes.allSatisfy { $0.count == 100 && $0.allSatisfy(\.isFinite) }

        var repetitions: [StrengthRepetitionReference.Repetition] = []
        let setEvidence: StrengthSetReference.Evidence
        if !qualified || (adjacent && discontinuity) {
            // A consecutive second with a different clock phase, index or
            // metadata cannot be bridged; discard it conservatively.
            resetCounter()
            setEvidence = .invalid
        } else {
            switch evidence {
            case .exercise(let name):
                if let policy = policies[name] {
                    if label != name {
                        counter = StrengthRepetitionReference(policy: policy.repetition)
                        label = name
                    }
                    if var current = counter {
                        for i in 0..<100 {
                            if let rep = try current.consume(tick: start + i,
                                                            value: axes[policy.axis][i] * policy.polarity) {
                                repetitions.append(rep)
                            }
                        }
                        counter = current
                    }
                    setEvidence = .exercise(name, reps: repetitions.count)
                } else {
                    resetCounter()
                    setEvidence = .unknown
                }
            case .rest:
                resetCounter()
                setEvidence = .rest
            case .unknown:
                resetCounter()
                setEvidence = .unknown
            }
        }
        let events = try sets.consume(start: start, end: end, evidence: setEvidence)
        return Observation(subsecondQ15: h.subsecond, observedAt: end,
                           qualified: qualified && !(adjacent && discontinuity),
                           repetitions: repetitions, setEvents: events)
    }

    mutating func finish() -> [StrengthSetReference.Event] {
        closed = true
        resetCounter()
        return sets.finish()
    }
}

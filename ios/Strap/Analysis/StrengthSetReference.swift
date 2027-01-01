import Foundation

/// Research-only causal set/rest grouping. Counts must come from an independently
/// qualified repetition detector, not from classification or inferred rest.
struct StrengthSetReference {
    enum Evidence: Equatable {
        case exercise(String, reps: Int), rest, unknown, invalid
    }
    enum Kind: String { case confirmed, ended, interrupted, restStarted, restEnded, restInterrupted }
    enum Reason: String { case rest, competing, unknown, invalid, gap, streamEnd }
    struct Event: Equatable {
        let kind: Kind
        let label: String?
        let start: Int
        let end: Int
        let observedAt: Int
        let reps: Int
        let reason: Reason?
    }
    enum InputError: Error { case invalidWindow }
    private struct SetState {
        let label: String
        let start: Int
        var end: Int
        var windows: Int
        var reps: Int
        var confirmed: Bool
    }
    private let width: Int
    private let minimumWindows: Int
    private let minimumReps: Int
    private var previous: Int?
    private var current: SetState?
    private var rest: (start: Int, end: Int)?
    private var closed = false

    init?(width: Int = 5, minimumWindows: Int = 2, minimumReps: Int = 2) {
        guard width > 0, minimumWindows > 0, minimumReps > 0 else { return nil }
        self.width = width
        self.minimumWindows = minimumWindows
        self.minimumReps = minimumReps
    }

    private func event(_ kind: Kind, _ s: SetState, at t: Int, reason: Reason? = nil) -> Event {
        Event(kind: kind, label: s.label, start: s.start, end: s.end,
              observedAt: t, reps: s.reps, reason: reason)
    }

    private mutating func stopSet(at t: Int, reason: Reason, interrupted: Bool) -> [Event] {
        defer { current = nil }
        guard let s = current, s.confirmed else { return [] }
        return [event(interrupted ? .interrupted : .ended, s, at: t, reason: reason)]
    }

    private mutating func stopRest(at t: Int, reason: Reason?, interrupted: Bool) -> [Event] {
        defer { rest = nil }
        guard let r = rest else { return [] }
        return [Event(kind: interrupted ? .restInterrupted : .restEnded, label: nil,
                      start: r.start, end: r.end, observedAt: t, reps: 0, reason: reason)]
    }

    mutating func consume(start: Int, end: Int, evidence: Evidence) throws -> [Event] {
        guard !closed, start >= 0, end >= start, end-start == width,
              previous.map({ start >= $0 }) ?? true else { throw InputError.invalidWindow }
        if case let .exercise(label, reps) = evidence {
            guard !label.isEmpty, reps >= 0 else { throw InputError.invalidWindow }
            if start == previous, let s = current, s.label == label {
                guard !s.reps.addingReportingOverflow(reps).overflow,
                      s.windows < Int.max else { throw InputError.invalidWindow }
            }
        }
        var out: [Event] = []
        if let previous, start != previous {
            out += stopSet(at: end, reason: .gap, interrupted: true)
            out += stopRest(at: end, reason: .gap, interrupted: true)
        }
        previous = end
        switch evidence {
        case let .exercise(label, reps):
            out += stopRest(at: end, reason: nil, interrupted: false)
            if current?.label != label {
                out += stopSet(at: end, reason: .competing, interrupted: false)
                current = SetState(label: label, start: start, end: end, windows: 0, reps: 0, confirmed: false)
            }
            if var s = current {
                s.end = end; s.windows += 1; s.reps += reps
                if !s.confirmed && s.windows >= minimumWindows && s.reps >= minimumReps {
                    s.confirmed = true
                    out.append(event(.confirmed, s, at: end))
                }
                current = s
            }
        case .rest:
            let ended = stopSet(at: end, reason: .rest, interrupted: false)
            out += ended
            if let r = rest { rest = (r.start, end) }
            else if !ended.isEmpty {
                rest = (start, end)
                out.append(Event(kind: .restStarted, label: nil, start: start, end: end,
                                 observedAt: end, reps: 0, reason: nil))
            }
        case .unknown, .invalid:
            let reason: Reason = evidence == .unknown ? .unknown : .invalid
            out += stopSet(at: end, reason: reason, interrupted: true)
            out += stopRest(at: end, reason: reason, interrupted: true)
        }
        return out
    }

    /// EOF is interruption, never evidence of a completed live set or rest.
    mutating func finish() -> [Event] {
        closed = true
        guard let previous else { return [] }
        let sets = stopSet(at: previous, reason: .streamEnd, interrupted: true)
        return sets + stopRest(at: previous, reason: .streamEnd, interrupted: true)
    }
}

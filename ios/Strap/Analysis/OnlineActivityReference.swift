import Foundation

/// Causal fixed-window activity grouping. Research only; no persistence.
/// All times are in caller clock units, not wall-clock notification times.
struct OnlineActivityReference {
    struct Event: Equatable {
        enum Kind: String { case confirmed, paused, resumed, ended }
        enum Reason: String {
            case gap, invalid, competing
            case nonTarget = "non_target"
            case pauseLimit = "pause_limit"
            case streamEnd = "stream_end"
        }
        let kind: Kind
        let label: String
        let start: Int
        let end: Int
        let observedAt: Int
        let reason: Reason?
    }

    enum InputError: Error { case invalidWindow }
    private struct Run {
        let label: String
        let start: Int
        var end: Int
        var count: Int = 1
        var pauses: Int = 0
    }
    private static let targets: Set<String> = ["walking", "stairs", "cycling", "running"]
    private let width: Int
    private let minimum: Int
    private let bridge: Int
    private var previous: Int?
    private var run: Run?
    private var closed = false

    init?(width: Int = 500, minimum: Int = 2, bridge: Int = 1) {
        guard width > 0, minimum > 0, bridge >= 0 else { return nil }
        self.width = width
        self.minimum = minimum
        self.bridge = bridge
    }

    private func event(_ kind: Event.Kind, _ run: Run, at time: Int,
                       reason: Event.Reason? = nil) -> Event {
        Event(kind: kind, label: run.label, start: run.start, end: run.end,
              observedAt: time, reason: reason)
    }

    private mutating func endRun(at time: Int, reason: Event.Reason) -> [Event] {
        defer { run = nil }
        guard let current = run, current.count >= minimum else { return [] }
        return [event(.ended, current, at: time, reason: reason)]
    }

    /// A nil label is a valid abstention only when valid is true. Missing
    /// windows, invalid data and known non-target labels cannot be bridged.
    mutating func consume(start: Int, end: Int, label: String?, valid: Bool = true) throws -> [Event] {
        guard !closed, start >= 0, end >= start, end - start == width,
              previous.map({ start >= $0 }) ?? true else { throw InputError.invalidWindow }
        var out: [Event] = []
        if let previous, start != previous { out += endRun(at: end, reason: .gap) }
        previous = end
        if !valid {
            out += endRun(at: end, reason: .invalid)
        } else if let label, Self.targets.contains(label) {
            if var current = run, current.label == label {
                let wasPaused = current.pauses > 0
                current.end = end
                current.count += 1
                current.pauses = 0
                run = current
                if wasPaused && current.count > minimum { out.append(event(.resumed, current, at: end)) }
            } else {
                out += endRun(at: end, reason: .competing)
                run = Run(label: label, start: start, end: end)
            }
            if let current = run, current.count == minimum { out.append(event(.confirmed, current, at: end)) }
        } else if label != nil {
            out += endRun(at: end, reason: .nonTarget)
        } else if var current = run {
            if current.pauses < bridge {
                current.pauses += 1
                run = current
                if current.pauses == 1 && current.count >= minimum { out.append(event(.paused, current, at: end)) }
            } else {
                out += endRun(at: end, reason: .pauseLimit)
            }
        }
        return out
    }

    /// Explicit offline closure, not a live end decision. Idempotent.
    mutating func finish() -> [Event] {
        closed = true
        guard let previous else { return [] }
        return endRun(at: previous, reason: .streamEnd)
    }
}

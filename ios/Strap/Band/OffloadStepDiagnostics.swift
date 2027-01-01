import Foundation

/// Bounded aggregate diagnostics, never a step total or scoring input.
/// Logs no absolute counter values or timestamps.
struct OffloadStepDiagnostics {
    private(set) var records = 0
    private(set) var missing = 0
    private(set) var zeros = 0
    private(set) var changes = 0
    private(set) var wraps = 0
    private(set) var resets = 0
    private(set) var discontinuities = 0
    private(set) var plausibleAdvance = 0
    private var previous: (unix: Int, counter: Int)?

    mutating func observe(unix: Int, counter: Int?, wearing: Bool) {
        guard let counter, (0...65535).contains(counter) else {
            missing += 1
            previous = nil
            return
        }
        records += 1
        if counter == 0 { zeros += 1 }
        guard wearing else { previous = nil; return }
        guard let before = previous else {
            previous = (unix, counter)
            return
        }
        let elapsed = unix - before.unix
        guard (1...10).contains(elapsed) else {
            discontinuities += 1
            previous = elapsed > 0 ? (unix, counter) : nil
            return
        }
        defer { previous = (unix, counter) }
        guard counter != before.counter else { return }
        changes += 1
        if counter < before.counter {
            guard before.counter >= StepCounter.wrapFloor,
                  counter <= StepCounter.wrapCeiling else { resets += 1; return }
            wraps += 1
        }
        let advance = StepCounter.delta(from: before.counter, to: counter, seconds: elapsed)
        guard advance <= StepCounter.maxStepsPerSecond * elapsed else {
            discontinuities += 1
            return
        }
        plausibleAdvance += advance
    }

    var summary: String {
        "records=\(records) missing=\(missing) zeros=\(zeros) changes=\(changes) wraps=\(wraps) resets=\(resets) discontinuities=\(discontinuities) plausibleAdvance=\(plausibleAdvance)"
    }
}

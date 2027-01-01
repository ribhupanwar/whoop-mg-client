import Foundation

/// Compact source proof for the recorded-step lower bound. The raw history
/// archive has one selected row per second, not one row per device. Never
/// infer a device from a selected timestamp, an old preference, or the
/// current connection when an earlier write completes.
struct DurableStepObservation: Equatable, Sendable {
    enum State: Int, Sendable { case noCounter = 0, counter = 1, barrier = 2 }

    let unix: Int
    let source: String?
    let state: State
    let counter: Int?
    let selector: Int?

    static func verifiedSource(_ source: String?) -> String? {
        guard let source, let id = UUID(uuidString: source) else { return nil }
        return id.uuidString
    }

    /// The ledger displays current-day captured observations. A four-day
    /// admission horizon covers today and two previous local days, including
    /// timezone changes. Existing evidence and all raw records are retained.
    static func inAdmissionWindow(_ unix: Int, now: Date = Date()) -> Bool {
        let seconds = now.timeIntervalSince1970
        return seconds.isFinite && unix > 0 && Double(unix) >= seconds - 4 * 86_400
            && Double(unix) <= seconds + ClockDrift.futureToleranceS
    }

    static func barrier(unix: Int, source: String? = nil) -> Self {
        .init(unix: unix, source: verifiedSource(source), state: .barrier, counter: nil, selector: nil)
    }

    static func admitted(_ sample: V18Sample, source: String?) -> Self {
        guard let source = verifiedSource(source) else { return barrier(unix: sample.unix) }
        let selector = sample.auxiliaryDiagnostics?.stepOverrideRaw
        guard sample.wearing, StepCounter.isQualifiedStepSource(selector) else {
            return barrier(unix: sample.unix, source: source)
        }
        guard let counter = sample.stepCounter, (0..<StepCounter.modulus).contains(counter) else {
            return .init(unix: sample.unix, source: source, state: .noCounter, counter: nil, selector: nil)
        }
        return .init(unix: sample.unix, source: source, state: .counter, counter: counter, selector: selector)
    }

    /// Same-source duplicates and tombstones retain the existing ledger
    /// semantics. Two owners cannot certify the same globally selected row.
    func merging(_ other: Self) -> Self {
        precondition(unix == other.unix)
        guard let source, source == other.source else { return Self.barrier(unix: unix) }
        if state == .barrier || other.state == .barrier { return Self.barrier(unix: unix, source: source) }
        if state == .noCounter { return other }
        if other.state == .noCounter { return self }
        guard counter == other.counter, selector == other.selector else {
            return Self.barrier(unix: unix, source: source)
        }
        return self
    }

    /// The selected raw sample must itself supply the compact evidence used
    /// for counting. A discarded counter cannot borrow a different selected
    /// same-second sample; barriers are always conservative.
    func matchesSelectedSample(_ sample: V18Sample) -> Bool {
        guard let source else { return false }
        if state == .barrier { return true }
        let selected = Self.admitted(sample, source: source)
        return state == selected.state && counter == selected.counter && selector == selected.selector
    }

    /// Only an actual exact selected incoming payload can establish ownership.
    /// A rejected/displaced candidate or mixed/unknown source leaves a barrier.
    func requiringSelectedRow(_ selected: Bool) -> Self {
        guard selected, source != nil else { return Self.barrier(unix: unix) }
        return self
    }

    static func batch(_ samples: [V18Sample], source: String?) -> [Int: Self] {
        var byUnix: [Int: Self] = [:]
        for sample in samples {
            let incoming = admitted(sample, source: source)
            byUnix[sample.unix] = byUnix[sample.unix].map { $0.merging(incoming) } ?? incoming
        }
        return byUnix
    }
}

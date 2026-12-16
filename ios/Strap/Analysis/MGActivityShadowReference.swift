import Foundation

/// Research-only causal workout candidate, never an activity persistence caller.
/// Time is acquisition Q15 ticks, not phone receipt or notification time.
struct MGWorkoutGate {
    enum Evidence: Equatable { case rest, workout(String?), unknown }
    struct Event: Equatable {
        enum Kind: String { case confirmed, paused, resumed, ended, censored }
        let kind: Kind
        let start: UInt64
        let end: UInt64
        let observedAt: UInt64
        let name: String?
    }
    private struct Run {
        let start: UInt64
        var end: UInt64
        var name: String?
        var count = 1
        var rests = 0
    }
    private var run: Run?
    private var previousEnd: UInt64?
    private let on: Int
    private let off: Int

    init?(on: Int, off: Int) {
        guard (2...60).contains(on), (2...60).contains(off) else { return nil }
        self.on = on
        self.off = off
    }

    private func event(_ kind: Event.Kind, _ r: Run, at: UInt64) -> Event {
        Event(kind: kind, start: r.start, end: r.end, observedAt: at, name: r.name)
    }

    /// Missing/unknown evidence is not rest and never produces an ended event.
    mutating func invalidate(at time: UInt64) -> [Event] {
        defer { run = nil; previousEnd = nil }
        guard let r = run, r.count >= on else { return [] }
        return [event(.censored, r, at: max(time, r.end))]
    }

    mutating func consume(_ evidence: Evidence, start: UInt64, end: UInt64) -> [Event] {
        guard end > start else { return invalidate(at: end) }
        var out: [Event] = []
        if let previousEnd, previousEnd != start { out += invalidate(at: end) }
        previousEnd = end
        switch evidence {
        case .unknown:
            out += invalidate(at: end)
        case .workout(let label):
            if var r = run {
                let paused = r.rests > 0
                r.count += 1; r.end = end; r.rests = 0
                if r.name != label { r.name = nil }
                run = r
                if r.count == on { out.append(event(.confirmed, r, at: end)) }
                else if paused && r.count > on { out.append(event(.resumed, r, at: end)) }
            } else { run = Run(start: start, end: end, name: label) }
        case .rest:
            guard var r = run, r.count >= on else { run = nil; return out }
            r.rests += 1
            if r.rests == 1 { out.append(event(.paused, r, at: end)) }
            if r.rests >= off { out.append(event(.ended, r, at: end)); run = nil }
            else { run = r }
        }
        return out
    }
}

/// Only a CRC-verified R21 route may enter; this adapter does not acquire BLE.
/// No fitted model bundled. Domain string is compatibility, not proof of validation.
struct MGActivityShadowReference {
    struct Model {
        let domain: String
        let infer: ([Double]) -> MGWorkoutGate.Evidence
    }
    struct Counts: Equatable {
        var decoded = 0
        var invalid = 0
        var duplicate = 0
        var discontinuities = 0
        var qualified = 0
        var rejected = 0
        var noModel = 0
        var inferred = 0
        var incomplete = 0
    }
    private static let tick: UInt64 = 32_768
    private var gate: MGWorkoutGate
    private let model: Model?
    private var blocks: [Gen5IMUBuffer] = []
    private var lastTick: UInt64?
    private var lastBytes: [UInt8] = []
    private var config: [UInt8]?
    private var closed = false
    private(set) var counts = Counts()

    init?(model: Model? = nil, on: Int, off: Int) {
        guard let gate = MGWorkoutGate(on: on, off: off) else { return nil }
        self.gate = gate; self.model = model
    }

    private func timestamp(_ b: Gen5IMUBuffer) -> UInt64 {
        UInt64(b.unix) * Self.tick + UInt64(b.rawSubsecond)
    }

    private mutating func breakRun(at time: UInt64) -> [MGWorkoutGate.Event] {
        counts.incomplete += blocks.count
        blocks.removeAll(keepingCapacity: true); config = nil
        return gate.invalidate(at: time)
    }

    /// The caller must establish CRC and preserve stream identity. Never mix bands.
    mutating func ingestVerifiedInner(_ bytes: [UInt8]) -> [MGWorkoutGate.Event] {
        guard !closed else { return [] }
        guard let b = Gen5IMUBuffer.decode(bytes), b.rawSubsecond < 32768 else {
            counts.invalid += 1
            return breakRun(at: (lastTick ?? 0) + Self.tick)
        }
        counts.decoded += 1
        let t = timestamp(b)
        var out: [MGWorkoutGate.Event] = []
        if let last = lastTick {
            if t == last && bytes == lastBytes { counts.duplicate += 1; return [] }
            if t <= last {
                counts.discontinuities += 1
                return breakRun(at: last + Self.tick)
            }
            if t != last + Self.tick { counts.discontinuities += 1; out += breakRun(at: t) }
        }
        lastTick = t; lastBytes = bytes
        // Same per-block requirements as the existing ten-second descriptor.
        guard let m = b.rawMetadata, m.imuPeripheral == 4, m.accelODRHz == 100,
              m.accelCountRaw == 100, m.accelRangeRaw == 3, m.accelFlagsRaw == 0,
              m.gyroODRHz == 100, m.gyroCountRaw == 100,
              b.accelRailSampleCount == 0, b.gyroRailSampleCount == 0 else {
            counts.invalid += 1; out += breakRun(at: t + Self.tick); return out
        }
        let nextConfig = m.accelPrefix + Array(m.gyroPrefix.prefix(6))
        if let config, config != nextConfig { counts.discontinuities += 1; out += breakRun(at: t) }
        config = nextConfig; blocks.append(b)
        guard blocks.count == 10 else { return out }
        let start = timestamp(blocks[0]), end = t + Self.tick
        let vector = MotionHybridReference.qualifiedR21Features(blocks)
        blocks.removeAll(keepingCapacity: true)
        guard let vector else {
            counts.rejected += 1; out += gate.invalidate(at: end); return out
        }
        counts.qualified += 1
        guard let model, model.domain == MotionHybridReference.r21Domain else {
            counts.noModel += 1; out += gate.consume(.unknown, start: start, end: end); return out
        }
        counts.inferred += 1
        out += gate.consume(model.infer(vector), start: start, end: end)
        return out
    }

    /// EOF is censoring, not evidence of a physiological workout end.
    mutating func finish() -> [MGWorkoutGate.Event] {
        guard !closed else { return [] }
        closed = true
        return breakRun(at: (lastTick ?? 0) + Self.tick)
    }
}

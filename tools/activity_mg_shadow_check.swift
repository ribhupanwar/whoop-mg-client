import Foundation

@main
struct MGShadowCheck {
    typealias Gate = MGWorkoutGate
    typealias Shadow = MGActivityShadowReference
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        if !value() { fatalError(message) }
    }
    static func block(_ i: Int, gyro: Int = 100, rail: Bool = false) -> [UInt8] {
        var b = Array(repeating: UInt8(0), count: 1232)
        func put(_ n: Int, _ off: Int, _ size: Int) {
            for j in 0..<size { b[off+j] = UInt8(truncatingIfNeeded: n >> (j*8)) }
        }
        b[0] = 43; b[1] = 21; put(i, 3, 4); put(1000+i, 7, 4); put(123, 11, 2)
        b[13] = 4; put(100, 14, 2); put(100, 16, 2); b[18] = 3
        put(100, 620, 2); put(gyro, 622, 2); b[624] = 5
        if rail { put(32768, 632, 2) }
        return b
    }
    static func selfTest() {
        var gate = Gate(on: 2, off: 2)!
        check(gate.consume(.rest, start: 0, end: 10).isEmpty, "rest false confirm")
        check(gate.consume(.workout("squat"), start: 10, end: 20).isEmpty, "premature confirm")
        let confirm = gate.consume(.workout("squat"), start: 20, end: 30)
        check(confirm.count == 1 && confirm[0].kind == .confirmed && confirm[0].start == 10 && confirm[0].observedAt == 30 && confirm[0].name == "squat", "confirm")
        let pause = gate.consume(.rest, start: 30, end: 40)
        check(pause.count == 1 && pause[0].kind == .paused && pause[0].end == 30, "pause")
        let resume = gate.consume(.workout("press"), start: 40, end: 50)
        check(resume.count == 1 && resume[0].kind == .resumed && resume[0].name == nil, "resume/name conflict")
        _ = gate.consume(.rest, start: 50, end: 60)
        let end = gate.consume(.rest, start: 60, end: 70)
        check(end.count == 1 && end[0].kind == .ended && end[0].end == 50 && end[0].observedAt == 70, "end timing")
        _ = gate.consume(.workout(nil), start: 70, end: 80)
        check(gate.consume(.unknown, start: 80, end: 90).isEmpty, "unknown candidate")
        check(gate.consume(.workout(nil), start: 90, end: 100).isEmpty, "unknown borrowed confirmation")
        _ = gate.consume(.workout(nil), start: 100, end: 110)
        let censor = gate.consume(.unknown, start: 110, end: 120)
        check(censor.count == 1 && censor[0].kind == .censored && censor[0].end == 110, "unknown not rest")
        check(Gate(on: 1, off: 2) == nil && Gate(on: 2, off: 0) == nil, "bad policy")
        var none = Shadow(on: 2, off: 2)!
        for i in 0..<31 {
            check(none.ingestVerifiedInner(block(i, gyro: i == 0 ? 0 : 100, rail: i == 1)).isEmpty, "no-model false workout")
        }
        check(none.finish().isEmpty && none.counts.qualified == 2 && none.counts.noModel == 2 && none.counts.invalid == 2 && none.counts.incomplete == 9, "warmup/tail counts")
        let wrong = Shadow.Model(domain: "public-data", infer: { _ in fatalError("cross-domain invocation") })
        var cross = Shadow(model: wrong, on: 2, off: 2)!
        for i in 0..<20 { check(cross.ingestVerifiedInner(block(i)).isEmpty, "cross-domain event") }
        check(cross.counts.noModel == 2 && cross.counts.inferred == 0, "cross-domain counts")
        let mock = Shadow.Model(domain: MotionHybridReference.r21Domain, infer: { _ in .workout("synthetic") })
        var stream = Shadow(model: mock, on: 2, off: 2)!
        var events: [Gate.Event] = []
        for i in 0..<20 { events += stream.ingestVerifiedInner(block(i)) }
        check(events.count == 1 && events[0].kind == .confirmed && stream.counts.inferred == 2, "stream confirms")
        check(stream.ingestVerifiedInner(block(19)).isEmpty && stream.counts.duplicate == 1, "duplicate")
        let gap = stream.ingestVerifiedInner(block(21))
        check(gap.count == 1 && gap[0].kind == .censored, "gap not rest")
        check(stream.finish().isEmpty && stream.finish().isEmpty && stream.ingestVerifiedInner(block(22)).isEmpty, "EOF/idempotent")
        var config = Shadow(model: mock, on: 2, off: 2)!
        for i in 0..<20 { _ = config.ingestVerifiedInner(block(i)) }
        var changed = block(20); changed[624] = 4
        check(config.ingestVerifiedInner(changed).map(\.kind) == [.censored], "config change")
        var conflict = Shadow(model: mock, on: 2, off: 2)!
        for i in 0..<20 { _ = conflict.ingestVerifiedInner(block(i)) }
        var different = block(19); different[20] = 1
        check(conflict.ingestVerifiedInner(different).map(\.kind) == [.censored], "conflicting duplicate")
    }
    static func main() throws {
        if CommandLine.arguments.contains("--self-test") { selfTest(); print("synthetic assertions passed"); return }
        let input = try JSONDecoder().decode([[UInt8]].self, from: FileHandle.standardInput.readDataToEndOfFile())
        var stream = Shadow(on: 2, off: 2)!
        var events = 0
        for b in input { events += stream.ingestVerifiedInner(b).count }
        events += stream.finish().count
        let c = stream.counts
        let summary = ["decoded": c.decoded, "invalid": c.invalid, "duplicate": c.duplicate,
                       "discontinuities": c.discontinuities, "qualified": c.qualified, "rejected": c.rejected,
                       "no_model": c.noModel, "inferred": c.inferred, "incomplete": c.incomplete, "events": events]
        FileHandle.standardOutput.write(try JSONEncoder().encode(summary))
    }
}

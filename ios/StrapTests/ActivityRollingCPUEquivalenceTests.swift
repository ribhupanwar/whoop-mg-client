import Foundation
import XCTest
@testable import Strap

final class ActivityRollingCPUEquivalenceTests: XCTestCase {
    private let epoch = 1_794_681_000

    private func row(_ delta: Int, hr: Int = 65, step: Int? = 0,
                     source: Int? = nil, motion: Double? = 0.006,
                     gait: Int = 0) -> V18Sample {
        var diagnostics: V18AuxiliaryDiagnostics?
        if let source {
            var raw = [UInt8](repeating: 0, count: 112)
            raw[0] = 0x2f
            raw[1] = 18
            raw[56] = UInt8(source)
            diagnostics = V18AuxiliaryDiagnostics(inner: raw)
        }
        let unix = UInt32(epoch + delta)
        return V18Sample(header: .init(version: 18, flags: 0x80, recordIndex: unix,
                                      unix: unix, subsecQ15: 0),
                         heartRate: hr, rrIntervalsMS: [800], dynamicAccelG: motion,
                         stepCounter: step, activityClass: gait,
                         auxiliaryDiagnostics: diagnostics)
    }

    private func sourceStarts(_ rows: [V18Sample]) -> [Int] {
        var start = 0
        var previous: Int?
        return rows.enumerated().map { index, sample in
            let source = sample.auxiliaryDiagnostics?.stepOverrideRaw
            if index > 0, source != previous { start = index }
            previous = source
            return start
        }
    }

    private func checkRates(_ rows: [V18Sample], file: StaticString = #filePath,
                            line: UInt = #line) {
        let actual = ActivityDetect.canonicalStepRates(rows, sourceStarts: sourceStarts(rows))
        let expected = rows.indices.map { ActivityDetect.stepRate(rows, at: $0) }
        // The retained per-row reference handles invalid starting counters,
        // nil payloads, source changes, wrap/restart, elapsed and row limits.
        XCTAssertEqual(actual.map { $0?.bitPattern }, expected.map { $0?.bitPattern },
                       file: file, line: line)
    }

    func testBatchCadenceKeepsCounterAndSourceBoundaries() {
        let states: [Int?] = [nil, -1, 0, 1, 6, 65520, 65535, 65536]
        for times in [[0, 1, 2], [0, 10, 11], [0, 11, 12], [0, 60, 61]] {
            for a in states {
                for b in states {
                    for c in states {
                        checkRates([row(times[0], step: a), row(times[1], step: b),
                                    row(times[2], step: c)])
                    }
                }
            }
        }
        let sources: [Int?] = [nil, 0, 0x10, 0x63]
        var dense: [V18Sample] = []
        for index in 0..<200 {
            let counter: Int? = index % 11 == 0 ? nil : ((65000 + index * 4) & 0xffff)
            let source: Int? = sources[(index / 43) % sources.count]
            dense.append(row(index, step: counter, source: source))
        }
        checkRates(dense)
        var sparse: [V18Sample] = []
        for (index, sample) in dense.enumerated() {
            let delta = index + (index >= 72 ? 11 : 0) + (index >= 133 ? 61 : 0)
            let source = sample.auxiliaryDiagnostics?.stepOverrideRaw
            sparse.append(row(delta, step: sample.stepCounter, source: source))
        }
        checkRates(sparse)
    }

    /// Exact pinned slow reference, including existing arbitrary-input order.
    private func legacyBaselines(_ rows: [V18Sample]) -> [Double?] {
        var low = 0, high = 0
        var output: [Double?] = []
        for index in rows.indices {
            let unix = rows[index].unix
            while low < index && rows[low].unix < unix - ActivityDetect.baselineMaxAgeS { low += 1 }
            while high < index && rows[high].unix <= unix - ActivityDetect.baselineMinAgeS { high += 1 }
            if high > low {
                let window = rows[low..<high].map { Double($0.heartRate) }
                output.append(window.count >= ActivityDetect.baselineMinSamples ? Stats.median(window) : nil)
            } else {
                output.append(nil)
            }
        }
        return output
    }

    func testRollingMedianExactAtAgesAndNonzeroWindowOffsets() {
        for count in [4, 5, 6, 600, 601, 602] {
            let rows = (0..<count).map { row($0, hr: $0 % 2 == 0 ? 35 : 220) }
            for age in [299, 300, 899, 900, 901, 10000] {
                let fixture = rows + [row(count + age, hr: 90)]
                XCTAssertEqual(ActivityDetect.baselineHRs(fixture).map { $0?.bitPattern },
                               legacyBaselines(fixture).map { $0?.bitPattern })
            }
        }
    }

    func testArbitraryBaselineFallbackRetainsOriginalOrderingAndValues() {
        var rows = (0..<650).map { row($0, hr: 35 + $0 % 186) }
        rows.append(row(20, hr: 221))
        rows.append(row(20, hr: 34))
        rows.reverse()
        XCTAssertEqual(ActivityDetect.baselineHRs(rows).map { $0?.bitPattern },
                       legacyBaselines(rows).map { $0?.bitPattern })
    }

    func testAcceptedWalkAndRejectedReplayPreserveSessionEvidence() {
        let rows = (0..<2100).map { i in
            let active = (900..<1800).contains(i)
            let counter = 100 + min(max(i - 899, 0), 900) * 2
            return row(i, hr: active ? 140 : 60, step: counter,
                       motion: active ? 0.14 : 0.006, gait: active ? 1 : 0)
        }
        let result = ActivityDetect.detect(rows)
        XCTAssertEqual(result.count, 1)
        guard let walk = result.first else { return }
        XCTAssertEqual(walk.kind, "walk")
        XCTAssertEqual(walk.startUnix, epoch + 900)
        XCTAssertEqual(walk.endUnix, epoch + 1799)
        XCTAssertEqual(walk.steps, 1798)
        XCTAssertEqual(walk.meanHR, 140)
        XCTAssertEqual(walk.walkTicks, 900)
        let replay = rows + [row(1200, hr: 0, step: 63000, motion: 0.2)]
        XCTAssertEqual(ActivityDetect.detect(replay), result)
    }
}

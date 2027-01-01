import Foundation
import XCTest
@testable import Strap

// Exact synthetic outputs from the pre-allocation-change ActivityDetect.
// No personal measurements, thresholds or physiological formulas changed.
private enum ActivityAllocationFixture {
    static let epoch=1794681000
    static func row(_ i:Int, hr:Int=60, steps:Int?=65_000, motion:Double?=0.004, rr:[Int]=[950], source:Int?=0, gait:Int=0, subsec:Int=0)->V18Sample {
        var diag:V18AuxiliaryDiagnostics?
        if let source {
            var inner=[UInt8](repeating:0,count:112)
            inner[0]=0x2F; inner[1]=18; inner[56]=UInt8(source)
            diag=V18AuxiliaryDiagnostics(inner:inner)
        }
        return V18Sample(header:.init(version:18,flags:0x80,recordIndex:UInt32(i),unix:UInt32(epoch+i),subsecQ15:subsec),heartRate:hr,rrIntervalsMS:rr,dynamicAccelG:motion,stepCounter:steps,activityClass:gait,auxiliaryDiagnostics:diag)
    }
    static func nights(_ from:Int,_ to:Int)->SleepPeriod { .init(startUnix:epoch+from,endUnix:epoch+to,quietFraction:1,meanHR:55,wakeEvents:0) }
    static func history(split:Bool=false)->[V18Sample] {
        var result:[V18Sample]=[], steps=65000
        for i in 0..<2400 {
            let moving=(900..<1600).contains(i) || (1900..<2300).contains(i)
            if moving { steps=(steps+3)&65535 }
            if split && (1740..<1800).contains(i) { continue }
            result.append(row(i,hr:moving ? 140:60,steps:steps,motion:moving ? 0.12:0.004,gait:moving ? 2:0))
        }
        return result
    }
    static func duplicateRows(highFirst:Bool)->[V18Sample] {
        let original=history()
        let steps=original[1100].stepCounter
        let a=row(1100,hr:180,steps:steps,motion:0.12,rr:[700,701,702],source:16,gait:1,subsec:5)
        let b=row(1100,hr:100,steps:steps,motion:0.12,rr:[700,701,702],source:99,gait:0,subsec:6)
        let invalid=row(1100,hr:0,steps:steps,motion:0.12,rr:[700,701,702,703],source:16,gait:2,subsec:7)
        return (highFirst ? [a,b,invalid]:[b,a,invalid]) + Array(original.reversed())
    }
}

final class ActivityAllocationEquivalenceTests: XCTestCase {
    private typealias F = ActivityAllocationFixture
    private struct DecisionSnapshot: Decodable, Equatable {
        let startUnix: Int
        let endUnix: Int
        let proposedKind: String?
        let observedSeconds: Int
        let supportedSeconds: Int
        let meanHR: Double
        let cadenceMedian: Double?
        let movementSeconds: Int
        let reason: String
    }
    private func check(_ rows: [V18Sample], sleep: [SleepPeriod] = [],
                       sessions: String, diagnostics: String,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        var decisions: [ActivityDecision] = []
        let actual = ActivityDetect.detect(rows, sleepPeriods: sleep, onDecision: { decisions.append($0) })
        let decoder = JSONDecoder()
        XCTAssertEqual(actual, try decoder.decode([ActivitySession].self, from: Data(sessions.utf8)),
                       file: file, line: line)
        let snapshot = try decoder.decode([DecisionSnapshot].self, from: JSONEncoder().encode(decisions))
        XCTAssertEqual(snapshot, try decoder.decode([DecisionSnapshot].self, from: Data(diagnostics.utf8)),
                       file: file, line: line)
    }
    func testChronologicalUniqueActivityMatchesLegacySessionsAndOrderedDiagnostics() throws {
        try check(F.history(),
                  sessions: #"[{"endUnix":1794682599,"kind":"run","maxHR":140,"meanHR":140,"runTicks":700,"startUnix":1794681900,"steps":2097,"walkTicks":0},{"endUnix":1794683299,"kind":"run","maxHR":140,"meanHR":140,"runTicks":367,"startUnix":1794682933,"steps":1098,"walkTicks":0}]"#,
                  diagnostics: #"[{"cadenceMedian":180,"endUnix":1794682599,"meanHR":140,"movementSeconds":700,"observedSeconds":700,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794681900,"supportedSeconds":700},{"cadenceMedian":180,"endUnix":1794683299,"meanHR":140,"movementSeconds":367,"observedSeconds":367,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794682933,"supportedSeconds":367}]"#)
    }

    func testSleepSegmentViewsPreserveGapAndRejectedWindowDiagnostics() throws {
        try check(F.history(split: true), sleep: [F.nights(1290, 1340), F.nights(2000, 1980)],
                  sessions: #"[{"endUnix":1794682289,"kind":"run","maxHR":140,"meanHR":140,"runTicks":390,"startUnix":1794681900,"steps":1167,"walkTicks":0},{"endUnix":1794683299,"kind":"run","maxHR":140,"meanHR":140,"runTicks":367,"startUnix":1794682933,"steps":1098,"walkTicks":0}]"#,
                  diagnostics: #"[{"cadenceMedian":180,"endUnix":1794682289,"meanHR":140,"movementSeconds":390,"observedSeconds":390,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794681900,"supportedSeconds":390},{"cadenceMedian":180,"endUnix":1794682599,"meanHR":140,"movementSeconds":258,"observedSeconds":258,"proposedKind":"run","reason":"Insufficient duration or confirmed evidence","startUnix":1794682342,"supportedSeconds":258},{"cadenceMedian":180,"endUnix":1794683299,"meanHR":140,"movementSeconds":367,"observedSeconds":367,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794682933,"supportedSeconds":367}]"#)
    }

    func testOutOfOrderReplayPrefersRicherAndFirstEqualQualityRow() throws {
        try check(F.duplicateRows(highFirst: true),
                  sessions: #"[{"endUnix":1794682599,"kind":"run","maxHR":180,"meanHR":140.05714285714285,"runTicks":699,"startUnix":1794681900,"steps":2091,"walkTicks":1},{"endUnix":1794683299,"kind":"run","maxHR":140,"meanHR":140,"runTicks":367,"startUnix":1794682933,"steps":1098,"walkTicks":0}]"#,
                  diagnostics: #"[{"cadenceMedian":180,"endUnix":1794682599,"meanHR":140.05714285714285,"movementSeconds":700,"observedSeconds":700,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794681900,"supportedSeconds":700},{"cadenceMedian":180,"endUnix":1794683299,"meanHR":140,"movementSeconds":367,"observedSeconds":367,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794682933,"supportedSeconds":367}]"#)
        try check(F.duplicateRows(highFirst: false),
                  sessions: #"[{"endUnix":1794682599,"kind":"run","maxHR":140,"meanHR":139.94285714285715,"runTicks":699,"startUnix":1794681900,"steps":2091,"walkTicks":0},{"endUnix":1794683299,"kind":"run","maxHR":140,"meanHR":140,"runTicks":367,"startUnix":1794682933,"steps":1098,"walkTicks":0}]"#,
                  diagnostics: #"[{"cadenceMedian":180,"endUnix":1794682599,"meanHR":139.94285714285715,"movementSeconds":700,"observedSeconds":700,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794681900,"supportedSeconds":700},{"cadenceMedian":180,"endUnix":1794683299,"meanHR":140,"movementSeconds":367,"observedSeconds":367,"proposedKind":"run","reason":"Confirmed in retained samples before overlap and persistence checks","startUnix":1794682933,"supportedSeconds":367}]"#)
    }

    func testCadenceWindowRetainsWrapExactSourceAndGapBoundaries() {
        let rows = [
            F.row(0, steps: 65534, source: 0), F.row(1, steps: 1, source: 0),
            F.row(2, steps: 3, source: 0), F.row(3, steps: 100, source: 16),
            F.row(4, steps: 102, source: 16), F.row(5, steps: 500, source: 99),
            F.row(6, steps: 120, source: 16), F.row(7, steps: 122, source: 16),
            F.row(70, steps: 128, source: 16)
        ]
        let expected: [Double?] = [nil, 180, 150, nil, 120, nil, nil, 120, nil]
        XCTAssertEqual(rows.indices.map { ActivityDetect.stepRate(rows, at: $0) }, expected)
    }
}

import Foundation

// Synthetic regression only: no clinical ground truth or device-night claims.
let start = 1_796_000_010
let length = 3 * 3600
let period = SleepPeriod(startUnix: start, endUnix: start + length - 1,
                         quietFraction: 0.98, meanHR: 60, wakeEvents: 0)
func makeSample(_ offset: Int, offWrist: Bool = false, sparseRR: Bool = false) -> V18Sample {
    let minute = offset / 60
    let isDeep = minute >= 30 && minute < 90
    let isREM = minute >= 110 && minute < 155
    let hr = offWrist ? 0 : (isDeep ? 54 : (isREM ? 66 + (offset % 5) : 60))
    let rr = isDeep
        ? [1080 + (offset.isMultiple(of: 2) ? -35 : 35)]
        : (isREM
            ? [900 + Int(80.0 * sin(Double(offset) / 15.0)) + (offset.isMultiple(of: 2) ? -12 : 12)]
            : [980 + (offset.isMultiple(of: 2) ? -20 : 20)])
    return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
        recordIndex: UInt32(start + offset), unix: UInt32(start + offset), subsecQ15: 0),
        heartRate: hr, rrIntervalsMS: offWrist || (sparseRR && offset % 3 != 0) ? [] : rr,
        dynamicAccelG: 0.01, gravityXG: 0, gravityYG: 0, gravityZG: 1, sleepState: 2)
}
let variants = [
    SleepStagerReplay.Variant(name: "v2_defaults_equal_v1", shadowV16: false, v2: SleepStager.V2Options()),
    SleepStagerReplay.Variant(name: "candidate_v4", shadowV16: false, v2: .candidateV4),
    SleepStagerReplay.Variant(name: "candidate_v4_quality_gated", shadowV16: false, v2: .candidateV4QualityGated)
]
let clean = (0..<length).map { makeSample($0) }
let gapStart = 80*60, gapEnd = 90*60
let missing = clean.filter { !((start + gapStart)..<(start + gapEnd)).contains($0.unix) }
let offWrist = (0..<length).map { makeSample($0, offWrist: (gapStart..<gapEnd).contains($0)) }
let sparseRR = (0..<length).map { makeSample($0, sparseRR: true) }
var failures: [String] = []
func require(_ condition: Bool, _ reason: String) {
    if !condition { failures.append(reason); print("FAIL: " + reason) }
}
func run(_ name: String, _ rows: [V18Sample], missingMinutes: Double = 0,
         absent: Bool = false) -> [String: SleepStaging] {
    let c = SleepStagerReplay.run(samples: rows, period: period, variants: variants)
    require(c.defaultsReproduceV1, name + ": default options diverged")
    var result: [String: SleepStaging] = [:]
    for entry in c.allResults {
        let s = entry.summary
        print("STAGE_RESULT case=\(name) model=\(entry.name) awake=\(s.wakeMinutes) light=\(s.lightMinutes) deep=\(s.deepMinutes) rem=\(s.remMinutes) unknown=\(s.unclassifiedMinutes) coverage=\(entry.staging.hrCoverage) conserved=\(entry.conservationHolds) latencyMs=\(entry.latencyMilliseconds)")
        require(entry.conservationHolds, name + "/" + entry.name + ": inconsistent duration")
        require(abs(s.totalSleepMinutes + s.wakeMinutes + s.unclassifiedMinutes - s.windowMinutes) < 1e-6,
                name + "/" + entry.name + ": total duration does not equal the fixed window")
        if absent {
            require(entry.staging.segments.isEmpty && !entry.staging.stageable,
                    name + "/" + entry.name + ": invented stage without HR")
        } else {
            require(entry.staging.stageable, name + "/" + entry.name + ": no usable staging")
        }
        if missingMinutes > 0 {
            require(s.unclassifiedMinutes >= missingMinutes - 1e-6,
                    name + "/" + entry.name + ": labelled missing HR time")
            require(!entry.staging.segments.contains {
                $0.startUnix < start + gapEnd && $0.endUnix > start + gapStart
            }, name + "/" + entry.name + ": segment intersects the missing-data gap")
        } else if !absent {
            require(s.unclassifiedMinutes < 1e-6, name + "/" + entry.name + ": complete HR window not conserved")
        }
        result[entry.name] = entry.staging
    }
    return result
}
let first = run("complete", clean)
let repeated = run("duplicate_reordered", clean + Array(clean.reversed()))
require(first == repeated, "duplicate/reordered identical samples changed staging")
_ = run("missing_10min", missing, missingMinutes: 10)
_ = run("off_wrist_10min", offWrist, missingMinutes: 10)
_ = run("sparse_rr", sparseRR)
_ = run("no_data", [], absent: true)
print("STAGE_VALIDATION synthetic=true cases=6 models=4 failures=\(failures.count)")
if !failures.isEmpty { exit(1) }

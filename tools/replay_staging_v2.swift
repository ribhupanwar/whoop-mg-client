import Foundation

// Offline V1 / V16 / V2 staging replay over STRAP's "Export sleep + wake context"
// CSV. Never run on a shared machine with someone else's health data; outputs
// are health data and must stay local unless the owner chooses to share them.

private struct ExportError: Error {
    let reason: String
}

private struct Capture {
    let samples: [V18Sample]
    let windowStart: Int
    let windowEnd: Int
}

private func load(_ path: String) throws -> Capture {
    let lines = try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isNewline)
    guard let header = lines.first else { throw ExportError(reason: "Empty export") }
    let columns = header.split(separator: ",").enumerated().reduce(into: [Substring: Int]()) {
        $0[$1.element] = $1.offset
    }
    var windowStart: Int?
    var windowEnd: Int?
    let samples: [V18Sample] = try lines.dropFirst().enumerated().map { index, line in
        // STRAP's sensor export contains only unquoted scalar fields and pipe-delimited RR.
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        func field(_ key: Substring) -> Substring {
            guard let column = columns[key], fields.indices.contains(column) else { return "" }
            return fields[column]
        }
        guard let unix = UInt32(field("unix")), let record = UInt32(field("record_index")),
              let subsecond = Int(field("subsec_q15")), let hr = Int(field("heart_rate_bpm")) else {
            throw ExportError(reason: "Invalid sensor record on line \(index + 2)")
        }
        if windowStart == nil { windowStart = Int(field("window_start_unix")) }
        if windowEnd == nil { windowEnd = Int(field("window_end_unix")) }
        return V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: record,
                                     unix: unix, subsecQ15: subsecond),
            heartRate: hr, rrIntervalsMS: field("rr_ms").split(separator: "|").compactMap { Int($0) },
            dynamicAccelG: Double(field("dynamic_accel_g")), gravityXG: Double(field("gravity_x_g")),
            gravityYG: Double(field("gravity_y_g")), gravityZG: Double(field("gravity_z_g")),
            skinTempC: Double(field("skin_temp_c")), sleepState: Int(field("band_state")),
            cardiacFlags: Int(field("cardiac_flags")), hrQualityFlags: Int(field("hr_quality_flags")),
            signalQualityLogVariance: Double(field("signal_quality_log_variance"))
        )
    }
    guard let windowStart, let windowEnd, windowEnd > windowStart else {
        throw ExportError(reason: "Export has no window_start_unix / window_end_unix columns")
    }
    return Capture(samples: samples, windowStart: windowStart, windowEnd: windowEnd)
}

private func usage() -> Never {
    FileHandle.standardError.write(Data("""
    Usage: TZ=<capture timezone> bash tools/replay_staging_v2.sh /abs/sleep-export.csv /abs/output-dir [deep=MIN light=MIN rem=MIN wake=MIN] [prior=/abs/earlier-sensor.csv ...]
    Reference minutes are optional, are used ONLY to print signed errors, and never tune anything.
    Supply up to 28 distinct non-overlapping earlier nights using prior=; at least five usable nights are required for personalized variants.

    """.utf8))
    exit(2)
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else { usage() }

do {
    let capture = try load(arguments[1])
    let outputDirectory = URL(fileURLWithPath: arguments[2], isDirectory: true)
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    var reference = SleepStagerReplay.Reference()
    var hasReference = false
    var priorPaths: [String] = []
    for argument in arguments.dropFirst(3) {
        if argument.hasPrefix("prior=") {
            let path = String(argument.dropFirst(6))
            guard !path.isEmpty, priorPaths.count < 28 else { throw ExportError(reason: "Invalid or excessive prior-night inputs") }
            priorPaths.append(path)
            continue
        }
        let parts = argument.split(separator: "=")
        guard parts.count == 2, let value = Double(parts[1]) else {
            throw ExportError(reason: "Bad reference argument \(argument)")
        }
        switch parts[0] {
        case "deep": reference.deep = value
        case "light": reference.light = value
        case "rem": reference.rem = value
        case "wake": reference.wake = value
        default: throw ExportError(reason: "Unknown reference stage \(parts[0])")
        }
        hasReference = true
    }
    let period = SleepPeriod(startUnix: capture.windowStart, endUnix: capture.windowEnd - 1,
                             quietFraction: 0, meanHR: 0, wakeEvents: 0)
    // Validate intervals before computing a baseline. Retain only small nightly
    // summaries, not the raw history of all prior nights. No current/future or
    // overlapping window may enter the retrospective personal reference.
    var priorSummaries: [(start: Int, end: Int, summary: SleepStager.NightHRSummary?)] = []
    for path in priorPaths {
        let prior = try load(path)
        guard prior.windowEnd <= capture.windowStart else {
            throw ExportError(reason: "Prior-night input overlaps or follows target night")
        }
        guard !priorSummaries.contains(where: {
            prior.windowStart < $0.end && $0.start < prior.windowEnd
        }) else { throw ExportError(reason: "Duplicate or overlapping prior-night input") }
        let priorPeriod = SleepPeriod(startUnix: prior.windowStart, endUnix: prior.windowEnd - 1,
                                      quietFraction: 0, meanHR: 0, wakeEvents: 0)
        var trace: [SleepStager.StageDecisionEvidence] = []
        _ = SleepStager.stage(samples: prior.samples, period: priorPeriod, decisionSink: { trace = $0 })
        priorSummaries.append((prior.windowStart, prior.windowEnd, SleepStager.nightHRSummary(trace: trace)))
    }
    let ordered = priorSummaries.sorted { $0.start < $1.start }
    let history: [SleepStager.NightHRSummary?] = ordered.map { $0.summary } + [nil]
    let baseline = SleepStager.priorNightBaselines(history).last ?? nil
    var variants = SleepStagerReplay.standardVariants
    if let baseline {
        variants += SleepStagerReplay.personalizedVariants(baseline: baseline)
        print("personal_baseline_nights=\(baseline.nights)")
    } else if !priorPaths.isEmpty {
        print("personal_baseline_unavailable: fewer than five usable prior nights")
    }
    let comparison = SleepStagerReplay.run(samples: capture.samples, period: period, variants: variants)
    var v1Final: [Int: SleepStage] = [:]
    for row in comparison.v1.trace { v1Final[row.startUnix] = row.finalStage }
    let session = "\(capture.windowStart)-\(capture.windowEnd)"
    for result in comparison.allResults {
        let csv = SleepStagerReplay.traceCSV(
            trace: result.trace, variant: result.name, algorithmVersion: "replay",
            timezoneIdentifier: TimeZone.current.identifier, sessionID: session, v1Final: v1Final)
        try Data(csv.utf8).write(to: outputDirectory.appendingPathComponent("trace-\(result.name).csv"),
                                 options: .atomic)
    }
    let summary = SleepStagerReplay.summaryCSV(night: session, comparison: comparison,
                                               reference: hasReference ? reference : nil)
    try Data(summary.utf8).write(to: outputDirectory.appendingPathComponent("summary.csv"), options: .atomic)
    print(summary, terminator: "")
    print("defaults_reproduce_v1=\(comparison.defaultsReproduceV1)")
    print("conservation_ok_all=\(comparison.allResults.allSatisfy { $0.conservationHolds })")
} catch {
    FileHandle.standardError.write(Data("Staging replay failed: \(error)\n".utf8))
    exit(1)
}

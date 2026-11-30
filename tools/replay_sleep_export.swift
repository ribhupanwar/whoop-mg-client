import Foundation

private struct ExportError: Error {
    let reason: String
}

private func load(_ path: String) throws -> [V18Sample] {
    let lines = try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isNewline)
    guard let header = lines.first else { throw ExportError(reason: "Empty export") }
    let columns = header.split(separator: ",").enumerated().reduce(into: [Substring: Int]()) {
        $0[$1.element] = $1.offset
    }
    return try lines.dropFirst().enumerated().map { index, line in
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
}

private func emit(_ value: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
    print(String(decoding: data, as: UTF8.self))
}

do {
    let samples = try load(CommandLine.arguments[1])
    let format = ISO8601DateFormatter()
    format.timeZone = Calendar.current.timeZone
    func date(_ unix: Int) -> String { format.string(from: Date(timeIntervalSince1970: Double(unix))) }
    emit(["kind": "capture", "timezone": Calendar.current.timeZone.identifier, "records": samples.count])
    for window in SleepDetect.detect(samples, traceSink: emit) {
        let stages = SleepStager.stage(samples: samples, period: window)
        emit(["kind": "sleep", "onset": date(window.startUnix), "wake": date(window.endUnix + 1),
              "durationSeconds": window.durationS, "wakeEvents": window.wakeEvents,
              "observedOnset": SleepDetect.hasObservedSleepOnset(at: window.startUnix, samples: samples),
              "observedFinalWake": SleepDetect.hasObservedFinalWake(after: window.endUnix + 1, samples: samples),
              "lightMinutes": stages.lightMinutes, "deepMinutes": stages.deepMinutes,
              "remMinutes": stages.remMinutes, "awakeMinutes": stages.wakeMinutes])
    }
} catch {
    FileHandle.standardError.write(Data("Sleep replay failed: \(error)\n".utf8))
    exit(1)
}

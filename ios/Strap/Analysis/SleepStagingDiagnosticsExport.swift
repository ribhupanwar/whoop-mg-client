import Foundation

/// Bounded, deterministic CSV export of sleep-staging diagnostics.
///
/// Produces local-only health data:
/// - `sensor.csv`: raw per-second input in the column schema read by
///   tools/replay_staging_v2.swift.
/// - `trace-<variant>.csv` per replay variant and `summary.csv`, produced by
///   SleepStagerReplay. Trace scores are log-emissions, not probabilities.
///
/// Nothing here changes staging, Recovery or HRV. Oversize exports are refused,
/// never silently truncated.
enum SleepStagingDiagnosticsExport {
    static let algorithmVersion = "sleep-staging-v2-shadow"
    /// One row per second. A 12-hour window is about 43,200 rows, so this is
    /// generous while still bounding memory and file size.
    static let maxSensorRows = 200_000

    /// Must match the columns read by tools/replay_staging_v2.swift.
    static let sensorHeader = [
        "unix", "record_index", "subsec_q15", "heart_rate_bpm", "rr_ms", "dynamic_accel_g",
        "gravity_x_g", "gravity_y_g", "gravity_z_g", "skin_temp_c", "band_state", "cardiac_flags",
        "hr_quality_flags", "signal_quality_log_variance", "window_start_unix", "window_end_unix"
    ]

    enum ExportError: Error, Equatable {
        case emptyWindow
        case noSamples
        case tooManyRows(Int)
    }

    /// Raw input rows inside the window, sorted for stable output. Duplicate
    /// seconds are kept as they arrived, so replay performs the same selection
    /// the stager performs.
    static func sensorCSV(samples: [V18Sample], period: SleepPeriod) throws -> String {
        let start = period.startUnix
        let end = period.endUnix + 1
        guard end > start else { throw ExportError.emptyWindow }
        let rows = samples
            .filter { $0.unix >= start && $0.unix < end }
            .sorted { lhs, rhs in
                if lhs.unix != rhs.unix { return lhs.unix < rhs.unix }
                if lhs.header.recordIndex != rhs.header.recordIndex {
                    return lhs.header.recordIndex < rhs.header.recordIndex
                }
                if lhs.header.subsecQ15 != rhs.header.subsecQ15 {
                    return lhs.header.subsecQ15 < rhs.header.subsecQ15
                }
                return lhs.heartRate < rhs.heartRate
            }
        guard !rows.isEmpty else { throw ExportError.noSamples }
        guard rows.count <= maxSensorRows else { throw ExportError.tooManyRows(rows.count) }

        var lines: [String] = [sensorHeader.joined(separator: ",")]
        lines.reserveCapacity(rows.count + 1)
        for sample in rows {
            let rr = sample.rrIntervalsMS.map(String.init).joined(separator: "|")
            lines.append([
                String(sample.unix),
                String(sample.header.recordIndex),
                String(sample.header.subsecQ15),
                String(sample.heartRate),
                rr,
                decimal(sample.dynamicAccelG, "%.4f"),
                decimal(sample.gravityXG, "%.4f"),
                decimal(sample.gravityYG, "%.4f"),
                decimal(sample.gravityZG, "%.4f"),
                decimal(sample.skinTempC, "%.2f"),
                integer(sample.sleepState),
                integer(sample.cardiacFlags),
                integer(sample.hrQualityFlags),
                decimal(sample.signalQualityLogVariance, "%.4f"),
                String(start),
                String(end)
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Every file for one night, keyed by file name. Deterministic for fixed input.
    static func diagnostics(samples: [V18Sample], period: SleepPeriod,
                            timezoneIdentifier: String, sessionID: String) throws -> [String: String] {
        let sensor = try sensorCSV(samples: samples, period: period)
        let comparison = SleepStagerReplay.run(samples: samples, period: period)
        var v1Final: [Int: SleepStage] = [:]
        for row in comparison.v1.trace { v1Final[row.startUnix] = row.finalStage }

        var files: [String: String] = [
            "sensor.csv": sensor
        ]
        for result in comparison.allResults {
            files["trace-\(result.name).csv"] = SleepStagerReplay.traceCSV(
                trace: result.trace, variant: result.name, algorithmVersion: algorithmVersion,
                timezoneIdentifier: timezoneIdentifier, sessionID: sessionID, v1Final: v1Final)
        }
        files["summary.csv"] = SleepStagerReplay.summaryCSV(night: sessionID, comparison: comparison)
        return files
    }

    /// Writes files atomically. Synchronous: call from a background task, never the main thread.
    static func write(_ files: [String: String], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, text) in files.sorted(by: { $0.key < $1.key }) {
            try Data(text.utf8).write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
        }
    }

    private static func decimal(_ value: Double?, _ format: String) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: format, value)
    }

    private static func integer(_ value: Int?) -> String {
        value.map(String.init) ?? ""
    }
}

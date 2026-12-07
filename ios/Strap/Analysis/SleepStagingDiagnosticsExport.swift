import Foundation

/// Bounded, deterministic CSV export of sleep-staging diagnostics.
///
/// Produces local-only health data:
/// - `sensor.csv`: raw per-second input in the column schema read by
///   tools/replay_staging_v2.swift.
/// - `trace-<variant>.csv` per replay variant and `summary.csv`. Trace scores are
///   log-emissions, not probabilities.
///
/// Two entry points produce identical bytes for the same input:
/// - `diagnostics` returns every file in memory (kept for tests and small nights).
/// - `writeDiagnostics` writes each file to disk as it is produced, runs each
///   variant exactly once, and releases each variant's trace before the next.
///
/// Nothing here changes staging, Recovery or HRV. Oversize exports are refused,
/// never silently truncated.
enum SleepStagingDiagnosticsExport {
    static let algorithmVersion = "sleep-staging-v2-shadow"
    /// One row per second. A 12-hour window is about 43,200 rows.
    static let maxSensorRows = 200_000
    /// Rows buffered before each disk write in the streaming path.
    static let sensorChunkRows = 2_000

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

    // MARK: - Sensor rows

    /// Rows inside the window in the deterministic order every export uses.
    /// Duplicate seconds are kept as they arrived, so replay performs the same
    /// selection the stager performs.
    static func orderedRows(samples: [V18Sample], period: SleepPeriod) throws -> [V18Sample] {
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
        return rows
    }

    static func sensorLine(_ sample: V18Sample, start: Int, end: Int) -> String {
        let rr = sample.rrIntervalsMS.map(String.init).joined(separator: "|")
        return [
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
        ].joined(separator: ",")
    }

    /// Whole sensor CSV in memory. Used by `diagnostics` and by tests.
    static func sensorCSV(samples: [V18Sample], period: SleepPeriod) throws -> String {
        let start = period.startUnix
        let end = period.endUnix + 1
        let rows = try orderedRows(samples: samples, period: period)
        var text = sensorHeader.joined(separator: ",") + "\n"
        for sample in rows {
            text += sensorLine(sample, start: start, end: end) + "\n"
        }
        return text
    }

    // MARK: - In-memory path (kept for tests and small nights)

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

    /// Writes an in-memory file set atomically. Synchronous: call off the main thread.
    static func write(_ files: [String: String], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, text) in files.sorted(by: { $0.key < $1.key }) {
            try writeAtomically(name, in: directory) { url in
                try Data(text.utf8).write(to: url, options: [.completeFileProtection])
            }
        }
    }

    // MARK: - Streaming path (bounded memory)

    /// Writes every file for one night directly to `directory`, one file at a time.
    ///
    /// Memory: the sample rows for the window (unavoidable with the current
    /// stager API), one sensor chunk of `sensorChunkRows` lines, one variant's
    /// trace, and a small summary buffer. Previously every variant trace and CSV
    /// string was held at once.
    ///
    /// Compute: each variant is staged exactly once. The V1 pass is reused for the
    /// trace-agreement column. The legacy `diagnostics` path ran a full replay
    /// comparison, which re-ran V1 inside each variant pass.
    ///
    /// Output bytes match `diagnostics` followed by `write` for the same input.
    /// Returns the file names written. Callers should remove `directory` on error.
    @discardableResult
    static func writeDiagnostics(samples: [V18Sample], period: SleepPeriod,
                                 timezoneIdentifier: String, sessionID: String,
                                 to directory: URL,
                                 variants: [SleepStagerReplay.Variant] = SleepStagerReplay.standardVariants
    ) throws -> [String] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var written: [String] = []

        try writeSensorCSV(samples: samples, period: period,
                           to: directory, name: "sensor.csv")
        written.append("sensor.csv")

        // Reference V1 pass. Its trace is needed for the agreement column and for
        // every variant's trace file. It is the only trace retained for the whole run.
        var v1Trace: [SleepStager.StageDecisionEvidence] = []
        let v1Staging = SleepStager.stage(samples: samples, period: period,
                                          decisionSink: { v1Trace = $0 },
                                          shadowV16: false, v2: nil)
        let v1Result = SleepStagerReplay.Result(
            name: "v1_production", staging: v1Staging,
            summary: SleepStagerReplay.summarize(v1Staging, period: period),
            trace: v1Trace, latencyMilliseconds: 0,
            conservationHolds: SleepStagerReplay.conservationHolds(v1Staging, period: period),
            epochAgreementWithV1: nil)
        var v1Final: [Int: SleepStage] = [:]
        for row in v1Trace { v1Final[row.startUnix] = row.finalStage }

        var summary = SleepStagerReplay.summaryCSV(
            night: sessionID, comparison: .init(v1: v1Result, variants: []))
        let summaryLines = summary.split(separator: "\n", omittingEmptySubsequences: true)
        summary = summaryLines.dropLast(0).joined(separator: "\n") + "\n"

        try writeText(SleepStagerReplay.traceCSV(
            trace: v1Trace, variant: v1Result.name, algorithmVersion: algorithmVersion,
            timezoneIdentifier: timezoneIdentifier, sessionID: sessionID, v1Final: v1Final),
            name: "trace-\(v1Result.name).csv", in: directory)
        written.append("trace-\(v1Result.name).csv")
        v1Trace.removeAll()

        for variant in variants {
            var trace: [SleepStager.StageDecisionEvidence] = []
            let staging = SleepStager.stage(samples: samples, period: period,
                                            decisionSink: { trace = $0 },
                                            shadowV16: variant.shadowV16, v2: variant.v2)
            let result = SleepStagerReplay.Result(
                name: variant.name, staging: staging,
                summary: SleepStagerReplay.summarize(staging, period: period),
                trace: trace, latencyMilliseconds: 0,
                conservationHolds: SleepStagerReplay.conservationHolds(staging, period: period),
                epochAgreementWithV1: agreement(trace, with: v1Final))

            // One summary row per variant, taken from the shared summary formatter so
            // number formatting cannot drift from the legacy path.
            let rowText = SleepStagerReplay.summaryCSV(
                night: sessionID, comparison: .init(v1: v1Result, variants: [result]))
            let rowLines = rowText.split(separator: "\n", omittingEmptySubsequences: true)
            if let variantRow = rowLines.last { summary += variantRow + "\n" }

            try writeText(SleepStagerReplay.traceCSV(
                trace: result.trace, variant: result.name, algorithmVersion: algorithmVersion,
                timezoneIdentifier: timezoneIdentifier, sessionID: sessionID, v1Final: v1Final),
                name: "trace-\(result.name).csv", in: directory)
            written.append("trace-\(result.name).csv")
        }

        try writeText(summary, name: "summary.csv", in: directory)
        written.append("summary.csv")
        return written.sorted()
    }

    /// Fraction of epochs common to both traces whose final stage matches V1.
    /// Same rule as `SleepStagerReplay.run`.
    static func agreement(_ trace: [SleepStager.StageDecisionEvidence],
                          with v1Final: [Int: SleepStage]) -> Double? {
        var common = 0
        var same = 0
        for row in trace {
            guard let reference = v1Final[row.startUnix] else { continue }
            common += 1
            if reference == row.finalStage { same += 1 }
        }
        return common > 0 ? Double(same) / Double(common) : nil
    }

    /// Streams the sensor CSV in chunks. Same bytes as `sensorCSV`.
    private static func writeSensorCSV(samples: [V18Sample], period: SleepPeriod,
                                       to directory: URL, name: String) throws {
        let start = period.startUnix
        let end = period.endUnix + 1
        let rows = try orderedRows(samples: samples, period: period)
        try writeAtomically(name, in: directory) { url in
            let created = FileManager.default.createFile(
                atPath: url.path, contents: nil,
                attributes: [.protectionKey: FileProtectionType.complete])
            guard created else { throw CocoaError(.fileWriteUnknown) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data((sensorHeader.joined(separator: ",") + "\n").utf8))
            var chunk = ""
            chunk.reserveCapacity(sensorChunkRows * 128)
            for (index, sample) in rows.enumerated() {
                chunk += sensorLine(sample, start: start, end: end)
                chunk += "\n"
                if (index + 1) % sensorChunkRows == 0 {
                    try handle.write(contentsOf: Data(chunk.utf8))
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty {
                try handle.write(contentsOf: Data(chunk.utf8))
            }
        }
    }

    private static func writeText(_ text: String, name: String, in directory: URL) throws {
        try writeAtomically(name, in: directory) { url in
            try Data(text.utf8).write(to: url, options: [.completeFileProtection])
        }
    }

    /// Writes to `<name>.partial` and moves it into place only when complete, so a
    /// failed export never leaves a truncated file under the final name.
    private static func writeAtomically(_ name: String, in directory: URL,
                                        body: (URL) throws -> Void) throws {
        let partial = directory.appendingPathComponent(name + ".partial")
        let final = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: partial)
        try body(partial)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: partial, to: final)
    }

    private static func decimal(_ value: Double?, _ format: String) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: format, value)
    }

    private static func integer(_ value: Int?) -> String {
        value.map(String.init) ?? ""
    }
}
